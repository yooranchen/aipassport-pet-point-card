/**
 * 浏览器内模拟积分卡：无硬件也能完整体验（演示模式）。
 *
 * 行为对齐契约：8 个家长槽位、密码错 5 次锁 60 秒、client_seq 幂等、
 * 0 起始流水索引、喂养进化、32 槽宠物仓库与整包 CRC 校验。
 */

import { crc32 } from './crc32.js';
import {
  BIND_STATE,
  ByteReader,
  ByteWriter,
  CardError,
  CardState,
  CONTROL_OP,
  FEED_META_SLOT,
  PET_SLOT_COUNT,
  PET_BOOK_SLOT_COUNT,
  CARD_TITLE_BYTES,
  STATUS,
  statusLabel,
  TxRecord,
  PetSlotInfo,
  stageGoal,
  feedXp,
  feedCost,
  clampCardTitle,
  reasonById,
  BUILT_IN_PETS,
  builtInPetById,
} from './protocol.js';
import { parsePetPackage } from './pet-package.js';

export class MockCard {
  constructor({
    deviceName = '小宝的积分卡',
    cardSuffix = '3F2A',
    latency = 120,
    clock = () => new Date(),
    seed = true,
  } = {}) {
    this.deviceName = deviceName;
    this.cardSuffix = cardSuffix;
    this.isMock = true;
    this.connected = true;
    this._latency = latency;
    this._clock = clock;
    this._onState = null;
    this._onDisconnect = null;

    this.totalPoints = 0;
    this.totalEarned = 0;
    this.writeCount = 0;
    this.bindState = BIND_STATE.UNBOUND;
    this.activePetId = 0;
    this.petElement = 0;
    this.petStage = 0;
    this.growthXp = 0;

    this._pinHash = null;
    this._authSlot = null;
    this.parentNames = new Map();
    this._failedAttempts = 0;
    this._lockUntil = 0;

    /** @type {TxRecord[]} */
    this.ledger = [];
    this._processed = new Set();
    this.petSlots = Array.from({ length: PET_SLOT_COUNT }, (_, slot) => ({
      slot,
      used: false,
      petId: 0,
      name: '',
      element: 0,
      crc32: 0,
      bytes: null,
    }));
    /** 卡上固定 4 个出战槽位，各自独立成长进度。 */
    this.petBook = Array.from({ length: PET_BOOK_SLOT_COUNT }, (_, slot) => ({
      used: false,
      active: slot === 0 ? 1 : 0,
      slot,
      petId: 0,
      stage: 0,
      warmth: 0,
      growthXp: 0,
    }));
    /** 卡片自定义标题（UTF-8 解码后的字符串），空串表示未设置。 */
    this.cardTitle = '';
    this._upload = null;
    this._resetUntil = 0;

    if (seed) this._seedDemo();
  }

  get state() {
    return new CardState({
      protoVersion: 1,
      bindState: this.bindState,
      totalPoints: this.totalPoints,
      totalEarned: this.totalEarned,
      writeCount: this.writeCount,
      activePetId: this.activePetId,
      petElement: this.petElement,
      petStage: this.petStage,
      growthXp: this.growthXp,
    });
  }

  get demoPin() {
    return '1234';
  }

  setHandlers({ onState, onDisconnect }) {
    this._onState = onState ?? null;
    this._onDisconnect = onDisconnect ?? null;
  }

  _publish() {
    this._onState?.(this.state);
  }

  _delay() {
    return this._latency > 0
      ? new Promise((resolve) => setTimeout(resolve, this._latency))
      : Promise.resolve();
  }

  async connect() {
    await this._delay();
    this.connected = true;
    if (this.bindState === BIND_STATE.AUTHENTICATED) this.bindState = BIND_STATE.UNAUTHENTICATED;
    this._authSlot = null;
    this._publish();
  }

  async startNotifications() {
    await this._delay();
  }

  async readState() {
    if (!this.connected) throw new CardError(null, '卡片已断开');
    return this.state;
  }

  async control(op, payload = new Uint8Array(0)) {
    await this._delay();
    if (!this.connected) throw new CardError(null, '卡片已断开');
    const reader = new ByteReader(payload);
    switch (op) {
      case CONTROL_OP.BIND:
        return this._onBind(reader);
      case CONTROL_OP.AUTH:
        return this._onAuth(reader);
      case CONTROL_OP.ADD:
        return this._onAdd(reader);
      case CONTROL_OP.SYNC_REQ:
        return this._onSync(reader);
      case CONTROL_OP.FEED:
        return this._onFeed(reader);
      case CONTROL_OP.RESET_BIND:
        return this._onReset();
      case CONTROL_OP.SET_PET:
        return this._onSetPet(reader);
      case CONTROL_OP.PET_LIST:
        return this._onPetList();
      case CONTROL_OP.PET_BEGIN:
        return this._onPetBegin(reader);
      case CONTROL_OP.PET_COMMIT:
        return this._onPetCommit(reader);
      case CONTROL_OP.PET_DELETE:
        return this._onPetDelete(reader);
      case CONTROL_OP.PET_BOOK_GET:
        return this._onBookGet(reader);
      case CONTROL_OP.PET_BOOK_SET_ACTIVE:
        return this._onBookSetActive(reader);
      case CONTROL_OP.PET_BOOK_SET_SLOT:
        return this._onBookSetSlot(reader);
      case CONTROL_OP.TITLE_SET:
        return this._onTitleSet(reader);
      case CONTROL_OP.TITLE_GET:
        return this._onTitleGet();
      default:
        return this._response(op, STATUS.NOT_ALLOWED);
    }
  }

  async syncHistory(sinceCount) {
    await this._delay();
    if (this.bindState !== BIND_STATE.AUTHENTICATED) {
      throw new CardError(STATUS.UNAUTHENTICATED, '未鉴权');
    }
    return this.ledger.filter((record) => record.index >= sinceCount);
  }

  async listPets() {
    await this._delay();
    return this.petSlots.map(
      (pet, slot) =>
        new PetSlotInfo({
          slot,
          used: pet.used,
          petId: pet.petId,
          name: pet.name,
          crc32: pet.crc32,
          element: pet.element,
        }),
    );
  }

  async uploadPet(bytes, onProgress = () => {}) {
    if (this.bindState !== BIND_STATE.AUTHENTICATED || this._authSlot === null) {
      throw new CardError(STATUS.UNAUTHENTICATED, '未鉴权');
    }
    const pkg = parsePetPackage(bytes);
    const begin = await this.control(
      CONTROL_OP.PET_BEGIN,
      new ByteWriter().u16(pkg.petId).u32(bytes.length).u32(crc32(bytes)).toBytes(),
    );
    if (begin.status !== STATUS.OK) throw new CardError(begin.status, statusLabel(begin.status));
    const slot = begin.data[0] ?? 0;

    const chunkSize = 200;
    for (let offset = 0; offset < bytes.length; offset += chunkSize) {
      const end = Math.min(offset + chunkSize, bytes.length);
      this._writePetChunk(offset, bytes.subarray(offset, end));
      onProgress(end / bytes.length);
      if (this._latency > 0) await new Promise((resolve) => setTimeout(resolve, 8));
    }
    const commit = await this.control(
      CONTROL_OP.PET_COMMIT,
      new ByteWriter().u16(pkg.petId).toBytes(),
    );
    if (commit.status !== STATUS.OK) throw new CardError(commit.status, statusLabel(commit.status));
    return { petId: pkg.petId, slot, bytesWritten: bytes.length };
  }

  async deletePet(petId) {
    const response = await this.control(
      CONTROL_OP.PET_DELETE,
      new ByteWriter().u16(petId).toBytes(),
    );
    if (response.status !== STATUS.OK) {
      throw new CardError(response.status, statusLabel(response.status));
    }
  }

  async disconnect() {
    if (!this.connected) return;
    this.connected = false;
    this._authSlot = null;
    this._onDisconnect?.();
  }

  /** 模拟卡片开机时打开的重置窗口（真实硬件为长按上键 5 秒）。 */
  openResetWindow(ms = 30000) {
    this._resetUntil = this._clock().getTime() + ms;
  }

  // ---------------------------------------------------------------- CONTROL

  _ok(op, bytes = new Uint8Array(0)) {
    return { op, status: STATUS.OK, data: bytes };
  }

  _response(op, status) {
    return { op, status, data: new Uint8Array(0) };
  }

  _onBind(reader) {
    if (this.bindState !== BIND_STATE.UNBOUND) {
      return this._response(CONTROL_OP.BIND, STATUS.NOT_ALLOWED);
    }
    const hash = reader.u32();
    const name = reader.fixedString(6);
    this._pinHash = hash;
    this.parentNames.clear();
    this.parentNames.set(1, name || '管理员');
    this.bindState = BIND_STATE.AUTHENTICATED;
    this._authSlot = 1;
    this._publish();
    return this._ok(CONTROL_OP.BIND, Uint8Array.of(1, 1));
  }

  _onAuth(reader) {
    if (this.bindState === BIND_STATE.UNBOUND) {
      return this._response(CONTROL_OP.AUTH, STATUS.NOT_ALLOWED);
    }
    const now = this._clock().getTime();
    if (this._lockUntil && now < this._lockUntil) {
      return this._response(CONTROL_OP.AUTH, STATUS.LOCKED);
    }
    const hash = reader.u32();
    const name = reader.fixedString(6);
    const hasFlags = reader.remaining >= 2;
    const registerNew = hasFlags ? (reader.u8() & 0x01) !== 0 : false;
    const knownSlot = hasFlags ? reader.u8() : 0;

    if (this._pinHash === null || hash !== this._pinHash) {
      this._failedAttempts += 1;
      if (this._failedAttempts >= 5) {
        this._lockUntil = now + 60000;
        this._failedAttempts = 0;
        this._publish();
        return this._response(CONTROL_OP.AUTH, STATUS.LOCKED);
      }
      return this._response(CONTROL_OP.AUTH, STATUS.WRONG_PIN);
    }
    this._failedAttempts = 0;
    this._lockUntil = 0;

    let slot;
    if (hasFlags) {
      if (registerNew) {
        slot = this._findSlot(name) ?? this._allocateSlot();
        if (slot === null) return this._response(CONTROL_OP.AUTH, STATUS.NO_SPACE);
        this.parentNames.set(slot, name || `家长${slot}`);
      } else if (knownSlot >= 1 && knownSlot <= 8 && this.parentNames.has(knownSlot)) {
        slot = knownSlot;
        if (name) this.parentNames.set(slot, name);
      } else {
        slot = this._findSlot(name) ?? 1;
        if (name) this.parentNames.set(slot, name);
      }
    } else {
      slot = this._findSlot(name);
      if (slot === null) {
        slot = this._allocateSlot();
        if (slot === null) return this._response(CONTROL_OP.AUTH, STATUS.NO_SPACE);
        this.parentNames.set(slot, name || `家长${slot}`);
      }
    }
    this.bindState = BIND_STATE.AUTHENTICATED;
    this._authSlot = slot;
    this._publish();
    return this._ok(CONTROL_OP.AUTH, Uint8Array.of(slot, slot === 1 ? 1 : 0));
  }

  _onAdd(reader) {
    if (this.bindState !== BIND_STATE.AUTHENTICATED || this._authSlot === null) {
      return this._response(CONTROL_OP.ADD, STATUS.UNAUTHENTICATED);
    }
    const seq = reader.u16();
    const delta = reader.i16();
    const reason = reader.u8();
    const ts = reader.u32();
    const key = `${this._authSlot}:${seq}`;
    if (this._processed.has(key)) {
      return this._ok(
        CONTROL_OP.ADD,
        new ByteWriter().i32(this.totalPoints).u32(this.writeCount).toBytes(),
      );
    }
    if (delta < 0 && this.totalPoints + delta < 0) {
      return this._response(CONTROL_OP.ADD, STATUS.INSUFFICIENT_POINTS);
    }
    this._processed.add(key);
    this._appendTx(delta, reason, this._authSlot, ts);
    this._publish();
    return this._ok(
      CONTROL_OP.ADD,
      new ByteWriter().i32(this.totalPoints).u32(this.writeCount).toBytes(),
    );
  }

  _onSync(reader) {
    reader.u32();
    if (this.bindState !== BIND_STATE.AUTHENTICATED) {
      return this._response(CONTROL_OP.SYNC_REQ, STATUS.UNAUTHENTICATED);
    }
    return this._ok(CONTROL_OP.SYNC_REQ, new ByteWriter().u32(this.writeCount).toBytes());
  }

  _onFeed(reader) {
    if (this.bindState !== BIND_STATE.AUTHENTICATED || this._authSlot === null) {
      return this._response(CONTROL_OP.FEED, STATUS.UNAUTHENTICATED);
    }
    const ts = reader.u32();
    const book = this._activeBook();
    if (!book || !book.used) {
      return this._response(CONTROL_OP.FEED, STATUS.NOT_ALLOWED);
    }
    if (book.stage >= 3) {
      // 满级：与固件一致，可互动、不扣分、不记账，仍返回 OK。
      return this._ok(
        CONTROL_OP.FEED,
        new ByteWriter().i32(this.totalPoints).u8(this.petStage).u16(this.growthXp).toBytes(),
      );
    }
    const stage = book.stage;
    const cost = feedCost(stage);
    if (this.totalPoints < cost) {
      return this._response(CONTROL_OP.FEED, STATUS.INSUFFICIENT_POINTS);
    }
    const xp = feedXp(stage);
    const goal = stageGoal(stage);
    this._appendTx(-cost, 0x20, FEED_META_SLOT, ts);

    // 与固件一致：蛋(stage 0)累计 warmth，幼体/成长体累计 growth_xp。
    // 破壳时 warmth 固定为蛋阶段目标 50，之后不再变化。
    let progress = (stage === 0 ? book.warmth : book.growthXp) + xp;
    let nextStage = stage;
    if (progress >= goal) {
      nextStage = stage + 1;
      progress = 0;
    }
    book.stage = nextStage;
    if (nextStage === 0) {
      book.warmth = progress;
      book.growthXp = 0;
    } else {
      book.warmth = stageGoal(0);   // 破壳后温暖固定满蛋目标
      book.growthXp = nextStage >= 3 ? stageGoal(2) : progress;
    }
    this._syncActiveScalars();
    this._publish();
    return this._ok(
      CONTROL_OP.FEED,
      new ByteWriter().i32(this.totalPoints).u8(this.petStage).u16(this.growthXp).toBytes(),
    );
  }

  /** 当前出战的 book 槽位（active=1），没有时回退 0 号。 */
  _activeBookIndex() {
    const index = this.petBook.findIndex((slot) => slot.active === 1);
    return index < 0 ? 0 : index;
  }

  _activeBook() {
    return this.petBook[this._activeBookIndex()] ?? null;
  }

  _elementOfPet(petId) {
    const warehouse = this.petSlots.find((slot) => slot.used && slot.petId === petId);
    if (warehouse?.element) return warehouse.element;
    return builtInPetById(petId)?.element ?? 0;
  }

  /** 把出战 book 槽的状态同步到 STATE 标量字段（旧协议/首页仍读它们）。 */
  _syncActiveScalars() {
    const book = this._activeBook();
    if (!book || !book.used) {
      this.activePetId = 0;
      this.petElement = 0;
      this.petStage = 0;
      this.growthXp = 0;
      return;
    }
    this.activePetId = book.petId;
    this.petElement = this._elementOfPet(book.petId);
    this.petStage = book.stage;
    // 与固件 STATE 的 progress 字段一致:蛋看 warmth,幼体/成长体看 growth_xp。
    this.growthXp = book.stage === 0 ? book.warmth : book.growthXp;
  }

  _onBookGet(reader) {
    const slot = reader.u8();
    if (slot < 0 || slot >= PET_BOOK_SLOT_COUNT) {
      return this._response(CONTROL_OP.PET_BOOK_GET, STATUS.NOT_ALLOWED);
    }
    const book = this.petBook[slot];
    return this._ok(
      CONTROL_OP.PET_BOOK_GET,
      new ByteWriter()
        .u8(book.used ? 1 : 0)
        .u8(book.active ? 1 : 0)
        .u8(book.slot)
        .u16(book.petId)
        .u8(book.stage)
        .u16(book.warmth)
        .u16(book.growthXp)
        .toBytes(),
    );
  }

  _onBookSetActive(reader) {
    if (this._authSlot === null) {
      return this._response(CONTROL_OP.PET_BOOK_SET_ACTIVE, STATUS.UNAUTHENTICATED);
    }
    const slot = reader.u8();
    const target = this.petBook[slot];
    if (!target) return this._response(CONTROL_OP.PET_BOOK_SET_ACTIVE, STATUS.NOT_ALLOWED);
    if (!target.used) return this._response(CONTROL_OP.PET_BOOK_SET_ACTIVE, STATUS.NOT_ALLOWED);
    for (const book of this.petBook) book.active = book.slot === slot ? 1 : 0;
    this._syncActiveScalars();
    this._publish();
    return this._ok(CONTROL_OP.PET_BOOK_SET_ACTIVE, new ByteWriter().u8(slot).toBytes());
  }

  _onBookSetSlot(reader) {
    if (this._authSlot === null) {
      return this._response(CONTROL_OP.PET_BOOK_SET_SLOT, STATUS.UNAUTHENTICATED);
    }
    const slot = reader.u8();
    const petId = reader.u16();
    const target = this.petBook[slot];
    if (!target) return this._response(CONTROL_OP.PET_BOOK_SET_SLOT, STATUS.NOT_ALLOWED);
    // pet_id=0 按契约表示清空该槽；否则宠物必须仍在 32 槽仓库中。
    if (petId !== 0) {
      const owned = this.petSlots.some((item) => item.used && item.petId === petId);
      if (!owned) return this._response(CONTROL_OP.PET_BOOK_SET_SLOT, STATUS.NOT_ALLOWED);
    }

    // 写入会覆盖旧宠物并把成长进度清零（固件同样如此）。
    const wasActive = target.active === 1;
    this.petBook[slot] = {
      used: petId !== 0,
      active: wasActive ? 1 : 0,
      slot,
      petId,
      stage: 0,
      warmth: 0,
      growthXp: 0,
    };
    // 清空当前出战槽时,与固件一致:顺延到第一个"非空"的其他槽。
    if (wasActive && petId === 0) {
      this.petBook[slot].active = 0;
      const next = this.petBook.findIndex((item, index) => index !== slot && item.used);
      if (next >= 0) {
        this.petBook[next].active = 1;
      } else {
        // 没有别的宠物:保持出战指针在这个已清空的槽(固件同样处理)。
        this.petBook[slot].active = 1;
      }
    }
    if (wasActive) this._syncActiveScalars();
    this._publish();
    return this._ok(
      CONTROL_OP.PET_BOOK_SET_SLOT,
      new ByteWriter().u8(slot).u16(petId).toBytes(),
    );
  }

  _onTitleGet() {
    return this._ok(
      CONTROL_OP.TITLE_GET,
      new ByteWriter().fixedString(this.cardTitle, CARD_TITLE_BYTES).toBytes(),
    );
  }

  _onTitleSet(reader) {
    if (this._authSlot === null) {
      return this._response(CONTROL_OP.TITLE_SET, STATUS.UNAUTHENTICATED);
    }
    // 与固件 points_title_normalize 一致:
    //  - payload 可不足 26 B,最多读 26 B
    //  - 读到第一个 NUL 为止
    //  - 非法 UTF-8 拒绝并回 NOT_ALLOWED(状态 7)
    //  - 按 8 字符 / 24 B 的完整字符边界截断,不做 trim
    const take = Math.min(reader.remaining, CARD_TITLE_BYTES);
    const raw = take > 0 ? reader.bytes(take) : new Uint8Array(0);
    let end = raw.indexOf(0);
    if (end < 0) end = raw.length;
    let decoded;
    try {
      decoded = new TextDecoder('utf-8', { fatal: true }).decode(raw.subarray(0, end));
    } catch {
      return this._response(CONTROL_OP.TITLE_SET, STATUS.NOT_ALLOWED);
    }
    this.cardTitle = clampCardTitle(decoded);
    return this._ok(CONTROL_OP.TITLE_SET);
  }

  _onReset() {
    if (!this._resetUntil || this._clock().getTime() > this._resetUntil) {
      return this._response(CONTROL_OP.RESET_BIND, STATUS.NOT_ALLOWED);
    }
    this.parentNames.clear();
    this._pinHash = null;
    this.bindState = BIND_STATE.UNBOUND;
    this._authSlot = null;
    this._resetUntil = 0;
    this._publish();
    return this._ok(CONTROL_OP.RESET_BIND);
  }

  _onSetPet(reader) {
    if (this._authSlot === null) {
      return this._response(CONTROL_OP.SET_PET, STATUS.UNAUTHENTICATED);
    }
    const petId = reader.u16();
    const pet = this.petSlots.find((slot) => slot.used && slot.petId === petId);
    if (!pet) return this._response(CONTROL_OP.SET_PET, STATUS.NOT_ALLOWED);

    // 旧版「按 petId 设当前」：优先激活已在书槽里的个体，否则覆盖当前槽，
    // 并沿用旧协议切换即重置成长的语义。
    let bookIndex = this.petBook.findIndex((item) => item.used && item.petId === petId);
    if (bookIndex < 0) bookIndex = this._activeBookIndex();
    for (const item of this.petBook) item.active = item.slot === bookIndex ? 1 : 0;
    const book = this.petBook[bookIndex];
    book.used = true;
    book.petId = petId;
    book.stage = 0;
    book.warmth = 0;
    book.growthXp = 0;
    this._syncActiveScalars();
    this._publish();
    return this._ok(CONTROL_OP.SET_PET, new ByteWriter().u16(petId).toBytes());
  }

  _onPetList() {
    const writer = new ByteWriter();
    for (const pet of this.petSlots) {
      if (!pet.used) continue;
      writer
        .u8(1)
        .u8(PET_SLOT_COUNT)
        .u16(pet.petId)
        .fixedString(pet.name, 16)
        .u32(pet.crc32);
    }
    writer.u8(PetSlotInfo.terminator).u8(PET_SLOT_COUNT);
    return this._ok(CONTROL_OP.PET_LIST, writer.toBytes());
  }

  _onPetBegin(reader) {
    if (this._authSlot === null) {
      return this._response(CONTROL_OP.PET_BEGIN, STATUS.UNAUTHENTICATED);
    }
    const petId = reader.u16();
    const totalLength = reader.u32();
    const crc = reader.u32();
    if (totalLength < 32 || totalLength > 1024 * 1024) {
      return this._response(CONTROL_OP.PET_BEGIN, STATUS.NO_SPACE);
    }
    let slot = this.petSlots.findIndex((pet) => pet.used && pet.petId === petId);
    if (slot < 0) slot = this.petSlots.findIndex((pet) => !pet.used);
    if (slot < 0) return this._response(CONTROL_OP.PET_BEGIN, STATUS.NO_SPACE);
    this._upload = {
      petId,
      totalLength,
      crc,
      slot,
      buffer: new Uint8Array(totalLength),
      received: 0,
    };
    return this._ok(CONTROL_OP.PET_BEGIN, Uint8Array.of(slot));
  }

  _onPetCommit(reader) {
    const petId = reader.u16();
    const upload = this._upload;
    if (!upload || upload.petId !== petId || upload.received !== upload.totalLength) {
      return this._response(CONTROL_OP.PET_COMMIT, STATUS.CRC_ERROR);
    }
    if (crc32(upload.buffer) !== upload.crc) {
      return this._response(CONTROL_OP.PET_COMMIT, STATUS.CRC_ERROR);
    }
    let pkg;
    try {
      pkg = parsePetPackage(upload.buffer);
    } catch {
      return this._response(CONTROL_OP.PET_COMMIT, STATUS.CRC_ERROR);
    }
    this.petSlots[upload.slot] = {
      slot: upload.slot,
      used: true,
      petId,
      name: pkg.name,
      element: pkg.element,
      crc32: upload.crc,
      bytes: Uint8Array.from(upload.buffer),
    };
    this._upload = null;
    return this._ok(CONTROL_OP.PET_COMMIT, new ByteWriter().u16(petId).toBytes());
  }

  _onPetDelete(reader) {
    if (this._authSlot === null) {
      return this._response(CONTROL_OP.PET_DELETE, STATUS.UNAUTHENTICATED);
    }
    const petId = reader.u16();
    if (petId === this.activePetId) {
      return this._response(CONTROL_OP.PET_DELETE, STATUS.NOT_ALLOWED);
    }
    const slot = this.petSlots.findIndex((pet) => pet.used && pet.petId === petId);
    if (slot < 0) return this._response(CONTROL_OP.PET_DELETE, STATUS.NOT_ALLOWED);
    this.petSlots[slot] = {
      slot,
      used: false,
      petId: 0,
      name: '',
      element: 0,
      crc32: 0,
      bytes: null,
    };
    return this._ok(CONTROL_OP.PET_DELETE, new ByteWriter().u16(petId).toBytes());
  }

  // ---------------------------------------------------------------- 内部

  _writePetChunk(offset, data) {
    const upload = this._upload;
    if (!upload) return;
    const end = Math.min(offset + data.length, upload.buffer.length);
    if (offset >= end) return;
    upload.buffer.set(data.subarray(0, end - offset), offset);
    upload.received = Math.max(upload.received, end);
  }

  _appendTx(delta, reasonId, slot, ts) {
    const index = this.writeCount;
    this.writeCount += 1;
    const record = new TxRecord({
      index,
      timestamp: ts,
      delta,
      reasonId,
      meta: ((slot & 0x0f) << 4) | 0,
    });
    this.ledger.push(record);
    if (this.ledger.length > 480) this.ledger.shift();
    this.totalPoints += delta;
    if (delta > 0) this.totalEarned += delta;
  }

  _findSlot(name) {
    if (!name) return null;
    for (const [slot, value] of this.parentNames.entries()) {
      if (value === name) return slot;
    }
    return null;
  }

  _allocateSlot() {
    for (let slot = 1; slot <= 8; slot += 1) {
      if (!this.parentNames.has(slot)) return slot;
    }
    return null;
  }

  _seedDemo() {
    const now = this._clock();
    this._pinHash = pinHashLocal('1234');
    this.bindState = BIND_STATE.UNAUTHENTICATED;
    this._authSlot = null;
    this.parentNames = new Map([
      [1, '妈妈'],
      [2, '爸爸'],
      [3, '奶奶'],
    ]);
    // 7 只内置宠物：与 web/pets/*.pet 的 id / 元素一一对应。
    BUILT_IN_PETS.forEach((pet, index) => {
      this.petSlots[index] = {
        slot: index,
        used: true,
        petId: pet.id,
        name: pet.name,
        element: pet.element,
        crc32: 0,
        bytes: null,
      };
    });

    // 卡上固定 4 槽：火羽团雀出战（幼体 20/100），另有蛋与成长体，末槽留空。
    // 与固件一致：破壳后 warmth 固定为 50，后续成长只记 growth_xp。
    const seedBook = [
      { petId: 101, stage: 1, warmth: 50, growthXp: 20, active: 1 },
      { petId: 104, stage: 0, warmth: 0, growthXp: 0, active: 0 },
      { petId: 105, stage: 2, warmth: 50, growthXp: 40, active: 0 },
      { petId: 0, stage: 0, warmth: 0, growthXp: 0, active: 0 },
    ];
    this.petBook = seedBook.map((entry, slot) => ({
      slot,
      used: entry.petId !== 0,
      active: entry.active,
      petId: entry.petId,
      stage: entry.stage,
      warmth: entry.warmth,
      growthXp: entry.growthXp,
    }));
    this._syncActiveScalars();

    const base = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const plan = [
      [0, 19, 20, 2, 0x04, 1],
      [0, 18, 5, 1, 0x02, 2],
      [1, 21, 0, 2, 0x01, 1],
      [1, 17, 30, -10, 0x10, 1],
      [2, 19, 10, 2, 0x04, 3],
      [2, 8, 5, 3, 0x03, 1],
      [3, 20, 0, 2, 0x01, 2],
      [3, 17, 40, 2, 0x05, 3],
      [4, 18, 30, 1, 0x06, 1],
      [5, 19, 0, 2, 0x04, 1],
      [5, 7, 30, 2, 0x01, 2],
      [6, 16, 0, -10, 0x10, 3],
      [6, 20, 30, 3, 0x03, 1],
      [7, 19, 15, 2, 0x04, 2],
      [8, 18, 0, 1, 0x02, 1],
      [9, 20, 10, 2, 0x01, 3],
      [11, 19, 30, 2, 0x04, 1],
      [12, 17, 0, 1, 0x06, 2],
      [14, 19, 0, 3, 0x03, 1],
      [16, 20, 0, 2, 0x01, 3],
    ];
    const entries = plan.map(([daysAgo, hour, minute, delta, reason, slot], index) => {
      let time = new Date(base.getFullYear(), base.getMonth(), base.getDate() - daysAgo, hour, minute);
      if (time.getTime() > now.getTime()) {
        time = new Date(now.getTime() - 12 * (index + 1) * 60000);
      }
      return { time, delta, reason, slot };
    });
    const sum = entries.reduce((total, entry) => total + entry.delta, 0);
    if (sum < 128) {
      entries.push({
        time: new Date(base.getTime() - 30 * 86400000),
        delta: 128 - sum,
        reason: 0xff,
        slot: 1,
      });
    }
    entries.sort((a, b) => a.time - b.time);
    for (const entry of entries) {
      this._appendTx(
        entry.delta,
        entry.reason,
        entry.slot,
        Math.floor(entry.time.getTime() / 1000),
      );
    }
    this.totalPoints = 128;
  }
}

function pinHashLocal(pin) {
  const text = `AIPASS${pin}`;
  let crc = 0xffffffff;
  for (let i = 0; i < text.length; i += 1) {
    crc ^= text.charCodeAt(i);
    for (let k = 0; k < 8; k += 1) crc = (crc & 1) !== 0 ? 0xedb88320 ^ (crc >>> 1) : crc >>> 1;
  }
  return (crc ^ 0xffffffff) >>> 0;
}
