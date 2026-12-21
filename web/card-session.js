/**
 * 家长会话层：把 BLE / 演示卡统一成「鉴权 → 加分 → 同步 → 喂养 → 宠物仓库」。
 *
 * 不依赖 DOM，可用 MockCard 在 Node 中单测。
 */

import {
  ByteReader,
  ByteWriter,
  CardError,
  CardState,
  CONTROL_OP,
  STATUS,
  FEED_META_SLOT,
  PET_BOOK_SLOT_COUNT,
  PetBookSlot,
  DEFAULT_CARD_TITLE,
  decodeCardTitle,
  encodeCardTitle,
  feedCost,
  statusLabel,
} from './protocol.js';
import { crc32String } from './crc32.js';
import { inspectPetBytes } from './pet-package.js';
import { createMemoryStore } from './storage.js';

export class CardSession {
  /**
   * @param {object} options
   * @param {any} options.transport BLE / MockCard
   * @param {string} options.cardKey 设备 id（演示模式为 demo）
   * @param {ReturnType<typeof createMemoryStore>} [options.store]
   * @param {() => Date} [options.clock]
   * @param {(session: CardSession) => void} [options.onUpdate]
   */
  constructor({ transport, cardKey, store = createMemoryStore(), clock = () => new Date(), onUpdate = () => {} }) {
    this.transport = transport;
    this.cardKey = cardKey;
    this.store = store;
    this.clock = clock;
    this.onUpdate = onUpdate;

    this.state = transport?.state ?? null;
    /** @type {import('./protocol.js').TxRecord[]} */
    this.history = [];
    /** @type {import('./protocol.js').PetSlotInfo[]} */
    this.pets = [];
    /** 卡上固定 4 个出战槽位；null 表示尚未读取（旧固件可能不支持）。 */
    this.petBook = null;
    /** 卡片自定义标题；null 表示尚未读取，'' 表示卡上为空。 */
    this.title = null;
    this.parent = null;
    this.busy = false;
    this.lastError = '';
    this.syncedCount = 0;
    this.connected = true;
    this.names = this.store.get(`names:${cardKey}`, {});
    this.pending = this.store.get(`pending:${cardKey}`, []);
    this._seq = this.store.get(`seq:${cardKey}`, 0);

    if (transport?.setHandlers) {
      transport.setHandlers({
        onState: (state) => {
          this.state = state;
          this._emit();
        },
        onDisconnect: () => {
          this.connected = false;
          this.lastError = '卡片连接已断开';
          this._emit();
        },
      });
    }
  }

  get isAuthenticated() {
    return Boolean(this.parent) && Boolean(this.state?.isAuthenticated);
  }

  get totalPoints() {
    return this.state?.totalPoints ?? 0;
  }

  get totalEarned() {
    return this.state?.totalEarned ?? 0;
  }

  get isDemo() {
    return Boolean(this.transport?.isMock);
  }

  get deviceName() {
    return this.transport?.deviceName ?? '积分卡';
  }

  /** 左上角标题：优先卡上自定义标题，空则用默认「我的积分卡」。 */
  get cardTitle() {
    return this.title || DEFAULT_CARD_TITLE;
  }

  /** 待同步的本地加分（乐观显示）。 */
  get pendingRecords() {
    return this.pending.map((entry, index) => ({
      index: -1 - index,
      timestamp: entry.ts,
      delta: entry.delta,
      reasonId: entry.reasonId,
      meta: entry.meta,
      pending: true,
      isEstimated: false,
      time: new Date(entry.ts * 1000),
    }));
  }

  _emit() {
    try {
      this.onUpdate(this);
    } catch (error) {
      console.warn('onUpdate failed', error);
    }
  }

  // ------------------------------------------------------------- 基础读取

  async readState() {
    this.state = await this.transport.readState();
    this._emit();
    return this.state;
  }

  async refresh() {
    const state = await this.transport.readState();
    this.state = state;
    if (state.isAuthenticated) {
      await this.flushPending();
      const incoming = await this.transport.syncHistory(this.syncedCount);
      this._mergeHistory(incoming);
      const maxIndex = this.history.reduce((max, record) => Math.max(max, record.index + 1), 0);
      this.syncedCount = Math.max(this.syncedCount, state.writeCount, maxIndex);
      this.pets = await this.transport.listPets();
      if (this.title === null) {
        // 标题是新协议（0x19）：只有旧固件明确回 NOT_ALLOWED 才退化为默认标题，
        // 其他错误（断链/CRC/鉴权）要保留 null 以便下次重试，不能被吞掉。
        try {
          await this.fetchTitle();
        } catch (error) {
          if (error instanceof CardError && error.status === STATUS.NOT_ALLOWED) {
            this.title = '';
          } else {
            this.lastError = error instanceof Error ? error.message : String(error);
          }
        }
      }
    }
    this._emit();
    return state;
  }

  _mergeHistory(records) {
    const map = new Map(this.history.map((record) => [record.index, record]));
    for (const record of records) map.set(record.index, record);
    this.history = [...map.values()].sort((a, b) => a.index - b.index);
  }

  // ------------------------------------------------------------- 鉴权

  /**
   * 首次绑定（BIND）或再次鉴权（AUTH，带新设备登记 flags 与 known_slot）。
   * @param {string} pin 4 位数字
   * @param {string} name 家长称呼（≤6 字节 UTF-8）
   */
  async authenticate(pin, name) {
    const displayName = String(name ?? '').trim() || '家长';
    if (!/^\d{4}$/.test(pin)) {
      return this._fail('请输入 4 位数字家长密码');
    }
    this.busy = true;
    this.lastError = '';
    this._emit();
    try {
      const current = this.state ?? (await this.transport.readState());
      this.state = current;
      const registration = this.store.get(`card:${this.cardKey}`, {
        registered: false,
        slot: 0,
        name: '',
      });
      const op = current.isBound ? CONTROL_OP.AUTH : CONTROL_OP.BIND;
      const writer = new ByteWriter().u32(crc32String(`AIPASS${pin}`)).fixedString(displayName, 6);
      if (op === CONTROL_OP.AUTH) {
        const isNewDevice = registration.registered ? 0 : 1;
        writer.u8(isNewDevice).u8(registration.slot || 0);
      }
      const response = await this.transport.control(op, writer.toBytes());
      if (response.status !== STATUS.OK) {
        this.lastError = statusLabel(response.status);
        this.state = await this.transport.readState().catch(() => this.state);
        return { ok: false, error: this.lastError, status: response.status };
      }
      const reader = new ByteReader(response.data);
      const slot = reader.remaining >= 1 ? reader.u8() : 1;
      const role = reader.remaining >= 1 ? reader.u8() : 0;
      this.parent = { slot, role, name: displayName };
      this.names = { ...this.names, [slot]: displayName };
      this.store.set(`names:${this.cardKey}`, this.names);
      this.store.set(`card:${this.cardKey}`, {
        registered: true,
        slot,
        name: displayName,
      });
      await this.refresh().catch(() => {});
      return { ok: true, slot, role };
    } catch (error) {
      return this._fail(error instanceof CardError ? error.message : `鉴权失败：${error.message}`);
    } finally {
      this.busy = false;
      this._emit();
    }
  }

  _fail(message) {
    this.lastError = message;
    this._emit();
    return { ok: false, error: message, status: null };
  }

  // ------------------------------------------------------------- 积分

  /**
   * 加分/扣分。同一 `client_seq` 在卡片上幂等，网络抖动时进入待同步队列。
   * @param {number} reasonId
   * @param {number} delta
   */
  async addPoints(reasonId, delta) {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const entry = {
      seq: this._nextSeq(),
      delta: delta | 0,
      reasonId: reasonId & 0xff,
      ts: Math.floor(this.clock().getTime() / 1000),
      meta: (this.parent.slot & 0x0f) << 4,
    };
    this.busy = true;
    this.lastError = '';
    this._emit();
    try {
      await this._sendAdd(entry);
      await this.refresh();
      return { ok: true, queued: false };
    } catch (error) {
      if (error instanceof CardError && error.status !== null) {
        this.lastError = error.message;
        throw error;
      }
      // 链路问题：先排队，重连后按同一 client_seq 补写（卡片幂等）。
      this.pending = [...this.pending, entry];
      this.store.set(`pending:${this.cardKey}`, this.pending);
      this.lastError = '暂时连不上卡片，已记为待同步';
      return { ok: true, queued: true };
    } finally {
      this.busy = false;
      this._emit();
    }
  }

  async _sendAdd(entry) {
    const payload = new ByteWriter()
      .u16(entry.seq)
      .i16(entry.delta)
      .u8(entry.reasonId)
      .u32(entry.ts)
      .toBytes();
    const response = await this.transport.control(CONTROL_OP.ADD, payload);
    if (response.status !== STATUS.OK) {
      throw new CardError(response.status, statusLabel(response.status));
    }
    const reader = new ByteReader(response.data);
    this.state = (this.state ?? new CardState()).copyWith({
      totalPoints: reader.i32(),
      writeCount: reader.u32(),
    });
    return response;
  }

  /** 补写离线队列；返回成功条数。 */
  async flushPending() {
    if (!this.pending.length || !this.isAuthenticated) return 0;
    let done = 0;
    const remaining = [];
    for (const entry of this.pending) {
      try {
        await this._sendAdd(entry);
        done += 1;
      } catch (error) {
        if (error instanceof CardError && error.status === STATUS.INSUFFICIENT_POINTS) {
          this.lastError = `一笔待同步加分因积分不足被丢弃（${entry.delta}）`;
          continue;
        }
        if (error instanceof CardError && error.status === STATUS.UNAUTHENTICATED) {
          remaining.push(entry);
          break;
        }
        if (error instanceof CardError && error.status !== null) {
          this.lastError = `一笔待同步记录被卡片拒绝：${error.message}`;
          continue;
        }
        remaining.push(entry);
      }
    }
    this.pending = remaining;
    this.store.set(`pending:${this.cardKey}`, this.pending);
    return done;
  }

  async feed() {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const beforeStage = this.state?.petStage ?? 0;
    this.busy = true;
    this.lastError = '';
    this._emit();
    try {
      const response = await this.transport.control(
        CONTROL_OP.FEED,
        new ByteWriter().u32(Math.floor(this.clock().getTime() / 1000)).toBytes(),
      );
      if (response.status !== STATUS.OK) {
        throw new CardError(response.status, statusLabel(response.status));
      }
      const reader = new ByteReader(response.data);
      const totalPoints = reader.i32();
      const petStage = reader.u8();
      const growthXp = reader.u16();
      this.state = (this.state ?? new CardState()).copyWith({ totalPoints, petStage, growthXp });
      await this.refresh();
      return {
        ok: true,
        evolved: petStage > beforeStage,
        stage: petStage,
        growthXp,
        cost: feedCost(beforeStage),
      };
    } catch (error) {
      this.lastError = error instanceof CardError ? error.message : `喂养失败：${error.message}`;
      throw error;
    } finally {
      this.busy = false;
      this._emit();
    }
  }

  // ------------------------------------------------------------- 宠物仓库

  async uploadPet(bytes, onProgress = () => {}) {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const preview = inspectPetBytes(bytes); // 抛出 PetImportError，message 可直接展示
    this.busy = true;
    this.lastError = '';
    this._emit();
    try {
      const result = await this.transport.uploadPet(bytes, onProgress);
      await this.refresh();
      return { ...preview, ...result };
    } catch (error) {
      this.lastError = error instanceof CardError ? error.message : `写入失败：${error.message}`;
      throw error;
    } finally {
      this.busy = false;
      this._emit();
    }
  }

  async deletePet(petId) {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    await this.transport.deletePet(petId);
    await this.refresh();
  }

  async setActivePet(petId) {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const response = await this.transport.control(
      CONTROL_OP.SET_PET,
      new ByteWriter().u16(petId).toBytes(),
    );
    if (response.status !== STATUS.OK) {
      throw new CardError(response.status, statusLabel(response.status));
    }
    await this.refresh();
  }

  // ------------------------------------------------------------- 卡上 4 槽宠物本

  /** 读取单个卡上槽位（0x15）。 */
  async fetchPetBookSlot(slot) {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const response = await this.transport.control(
      CONTROL_OP.PET_BOOK_GET,
      new ByteWriter().u8(slot & 0xff).toBytes(),
    );
    if (response.status !== STATUS.OK) {
      throw new CardError(response.status, statusLabel(response.status));
    }
    return PetBookSlot.fromBytes(response.data, slot);
  }

  /** 读取卡上全部 4 个槽位并缓存，供宠物页渲染。 */
  async fetchPetBook() {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const slots = [];
    for (let slot = 0; slot < PET_BOOK_SLOT_COUNT; slot += 1) {
      slots.push(await this.fetchPetBookSlot(slot));
    }
    this.petBook = slots;
    this._emit();
    return slots;
  }

  /** 把卡上第 slot 槽设为出战（0x16），返回卡片确认的出战槽位号。 */
  async setActivePetSlot(slot) {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const response = await this.transport.control(
      CONTROL_OP.PET_BOOK_SET_ACTIVE,
      new ByteWriter().u8(slot & 0xff).toBytes(),
    );
    if (response.status !== STATUS.OK) {
      throw new CardError(response.status, statusLabel(response.status));
    }
    const active = response.data.length >= 1 ? new ByteReader(response.data).u8() : slot;
    await this._refreshBookAfterWrite('切换出战');
    return active;
  }

  /**
   * 把仓库中的 petId 写入卡上第 slot 槽（0x17）。
   * 固件会重置该槽成长进度，调用方需在有旧进度时先二次确认。
   */
  async setPetBookSlot(slot, petId) {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const response = await this.transport.control(
      CONTROL_OP.PET_BOOK_SET_SLOT,
      new ByteWriter().u8(slot & 0xff).u16(petId & 0xffff).toBytes(),
    );
    if (response.status !== STATUS.OK) {
      throw new CardError(response.status, statusLabel(response.status));
    }
    const reader = new ByteReader(response.data);
    const confirmedSlot = reader.remaining >= 1 ? reader.u8() : slot;
    const confirmedPetId = reader.remaining >= 2 ? reader.u16() : petId;
    await this._refreshBookAfterWrite('写入卡槽');
    return { slot: confirmedSlot, petId: confirmedPetId };
  }

  /**
   * 槽位写操作成功后刷新状态。
   * 写已经落卡时不能假装成功并返回旧缓存；刷新失败时清空缓存并向调用方报错。
   */
  async _refreshBookAfterWrite(actionLabel) {
    try {
      await this.refresh();
      await this.fetchPetBook();
    } catch (error) {
      const reason = error instanceof Error ? error.message : String(error);
      this.petBook = null;
      this.lastError = `${actionLabel}成功，但刷新卡片数据失败：${reason}`;
      this._emit();
      throw new CardError(error instanceof CardError ? error.status : null, this.lastError);
    }
  }

  // ------------------------------------------------------------- 卡片标题

  /** 读取卡片标题（0x19）；空标题归一化为 ''。 */
  async fetchTitle() {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const response = await this.transport.control(CONTROL_OP.TITLE_GET);
    if (response.status !== STATUS.OK) {
      throw new CardError(response.status, statusLabel(response.status));
    }
    this.title = decodeCardTitle(response.data);
    this._emit();
    return this.title;
  }

  /**
   * 保存卡片标题（0x18）。入参会按 8 字符 / 26 B 字段自动裁剪，
   * 返回实际写入的标题字符串。
   */
  async setTitle(title) {
    if (!this.isAuthenticated) {
      throw new CardError(STATUS.UNAUTHENTICATED, '请先输入家长密码');
    }
    const encoded = encodeCardTitle(title);
    const response = await this.transport.control(CONTROL_OP.TITLE_SET, encoded);
    if (response.status !== STATUS.OK) {
      throw new CardError(response.status, statusLabel(response.status));
    }
    this.title = decodeCardTitle(encoded);
    this._emit();
    return this.title;
  }

  parentNameFor(record) {
    const slot = (record.meta >> 4) & 0x0f;
    if (slot === FEED_META_SLOT) return '卡片喂养';
    if (this.parent && slot === this.parent.slot) return this.parent.name || '我';
    return this.names[slot] || `家长${slot}`;
  }

  /** 本周（周一 00:00 起）新增积分。 */
  weeklyEarned(now = this.clock()) {
    const start = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    start.setDate(start.getDate() - ((now.getDay() + 6) % 7));
    return this.history
      .filter((record) => record.delta > 0 && record.time >= start)
      .reduce((sum, record) => sum + record.delta, 0);
  }

  todayEarned(now = this.clock()) {
    const start = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    return this.history
      .filter((record) => record.delta > 0 && record.time >= start)
      .reduce((sum, record) => sum + record.delta, 0);
  }

  async disconnect() {
    this.connected = false;
    await this.transport?.disconnect?.();
  }

  _nextSeq() {
    if (!this._seq) {
      this._seq = Math.floor(this.clock().getTime() / 1000) % 60000;
    }
    this._seq = (this._seq + 1) & 0xffff;
    if (this._seq === 0) this._seq = 1;
    this.store.set(`seq:${this.cardKey}`, this._seq);
    return this._seq;
  }
}
