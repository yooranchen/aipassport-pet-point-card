/**
 * AI Passport 积分卡 · 协议层（契约 v1）。
 *
 * 所有多字节整数均为小端（LE）。本模块不依赖 DOM，可直接在 Node 中单测。
 */

// ------------------------------------------------------------------ GATT

export const SERVICE_UUID = '0000a195-0000-1000-8000-00805f9b34fb';
export const STATE_UUID = '0000a196-0000-1000-8000-00805f9b34fb';
export const CONTROL_UUID = '0000a197-0000-1000-8000-00805f9b34fb';
export const HISTORY_UUID = '0000a198-0000-1000-8000-00805f9b34fb';
export const PET_XFER_UUID = '0000a199-0000-1000-8000-00805f9b34fb';
export const ADVERTISED_NAME_PREFIX = 'AIPASS-';

export const CONTROL_OP = Object.freeze({
  BIND: 0x01,
  AUTH: 0x02,
  ADD: 0x03,
  SYNC_REQ: 0x04,
  FEED: 0x05,
  RESET_BIND: 0x06,
  SET_PET: 0x07,
  PET_LIST: 0x10,
  PET_BEGIN: 0x11,
  PET_XFER: 0x12,
  PET_COMMIT: 0x13,
  PET_DELETE: 0x14,
  PET_BOOK_GET: 0x15,
  PET_BOOK_SET_ACTIVE: 0x16,
  PET_BOOK_SET_SLOT: 0x17,
  TITLE_SET: 0x18,
  TITLE_GET: 0x19,
});

export const STATUS = Object.freeze({
  OK: 0,
  UNAUTHENTICATED: 1,
  WRONG_PIN: 2,
  LOCKED: 3,
  NO_SPACE: 4,
  CRC_ERROR: 5,
  INSUFFICIENT_POINTS: 6,
  NOT_ALLOWED: 7,
});

const STATUS_LABELS = {
  0: '成功',
  1: '未鉴权，请先输入家长密码',
  2: '家长密码错误',
  3: '密码错误次数过多，已锁定 60 秒',
  4: '卡片空间不足',
  5: 'CRC 校验失败',
  6: '积分不足',
  7: '当前状态不允许该操作',
};

export function statusLabel(status) {
  return STATUS_LABELS[status] ?? `未知状态（${status}）`;
}

export const BIND_STATE = Object.freeze({
  UNBOUND: 0,
  UNAUTHENTICATED: 1,
  AUTHENTICATED: 2,
});

export const PARENT_SLOT_COUNT = 8;
export const HISTORY_CAPACITY = 480;
export const PET_SLOT_COUNT = 32;
export const PET_BOOK_SLOT_COUNT = 4;
export const FEED_META_SLOT = 15;

/** 卡片自定义标题：协议定长 26 B（UTF-8，NUL 结尾），UI 最多 8 个字符。 */
export const CARD_TITLE_BYTES = 26;
export const CARD_TITLE_MAX_CHARS = 8;
/**
 * 标题正文最多 24 B（= 8 个常用汉字）。
 * 与固件 POINTS_TITLE_MAX_UTF8 保持一致：24 B 正文后 title[24]/title[25] 必须为 NUL。
 * 不能按 CARD_TITLE_BYTES-1=25 算，否则 8 个汉字 + 1 个 emoji 这类组合
 * 网页会以为保存成功，固件却按 24 B 截断，两边显示不一致。
 */
export const CARD_TITLE_TEXT_BYTES = 24;
export const DEFAULT_CARD_TITLE = '我的积分卡';

/** 传输层错误：`status` 为空表示链路问题，不是卡片业务状态。 */
export class CardError extends Error {
  /**
   * @param {number|null} status
   * @param {string} message
   */
  constructor(status, message) {
    super(message);
    this.name = 'CardError';
    this.status = status;
  }
}

// ------------------------------------------------------------------ 字节工具

export class ByteWriter {
  constructor() {
    /** @type {number[]} */
    this._bytes = [];
  }

  get length() {
    return this._bytes.length;
  }

  u8(value) {
    this._bytes.push(value & 0xff);
    return this;
  }

  u16(value) {
    this._bytes.push(value & 0xff, (value >>> 8) & 0xff);
    return this;
  }

  u32(value) {
    this._bytes.push(
      value & 0xff,
      (value >>> 8) & 0xff,
      (value >>> 16) & 0xff,
      (value >>> 24) & 0xff,
    );
    return this;
  }

  i16(value) {
    return this.u16(value & 0xffff);
  }

  i32(value) {
    return this.u32(value >>> 0);
  }

  bytes(values) {
    for (const value of values) this._bytes.push(value & 0xff);
    return this;
  }

  /**
   * 定长 UTF-8 字段：超长按字符边界截断，不足补 0。
   * @param {string} text
   * @param {number} byteLength
   */
  fixedString(text, byteLength) {
    const encoded = new TextEncoder().encode(String(text ?? ''));
    if (encoded.length > byteLength) {
      let cut = byteLength;
      // 不要把一个 UTF-8 多字节字符截成半个。
      while (cut > 0 && (encoded[cut] & 0xc0) === 0x80) cut -= 1;
      this.bytes(encoded.subarray(0, cut));
      for (let i = cut; i < byteLength; i += 1) this._bytes.push(0);
      return this;
    }
    this.bytes(encoded);
    for (let i = encoded.length; i < byteLength; i += 1) this._bytes.push(0);
    return this;
  }

  /** @returns {Uint8Array} */
  toBytes() {
    return Uint8Array.from(this._bytes);
  }
}

export class ByteReader {
  /**
   * @param {Uint8Array|number[]} data
   * @param {number} [length]
   */
  constructor(data, length = data.length) {
    this._data = data;
    this._length = length;
    this.offset = 0;
  }

  get remaining() {
    return this._length - this.offset;
  }

  get isDone() {
    return this.offset >= this._length;
  }

  _ensure(count) {
    if (this.offset + count > this._length) {
      throw new RangeError(`需要 ${count} 字节，仅剩 ${this.remaining} 字节`);
    }
  }

  u8() {
    this._ensure(1);
    return this._data[this.offset++] & 0xff;
  }

  u16() {
    this._ensure(2);
    const value = (this._data[this.offset] & 0xff) | ((this._data[this.offset + 1] & 0xff) << 8);
    this.offset += 2;
    return value;
  }

  u32() {
    this._ensure(4);
    const d = this._data;
    const o = this.offset;
    const value =
      (d[o] & 0xff) |
      ((d[o + 1] & 0xff) << 8) |
      ((d[o + 2] & 0xff) << 16) |
      ((d[o + 3] & 0xff) << 24);
    this.offset += 4;
    return value >>> 0;
  }

  i16() {
    const value = this.u16();
    return value >= 0x8000 ? value - 0x10000 : value;
  }

  i32() {
    const value = this.u32();
    return value >= 0x80000000 ? value - 0x100000000 : value;
  }

  bytes(count) {
    this._ensure(count);
    const slice = this._data.slice(this.offset, this.offset + count);
    this.offset += count;
    return slice instanceof Uint8Array ? slice : Uint8Array.from(slice);
  }

  skip(count) {
    this._ensure(count);
    this.offset += count;
  }

  /** 读取定长 UTF-8 字段并去掉尾部 0。 */
  fixedString(byteLength) {
    const raw = this.bytes(byteLength);
    let end = raw.length;
    while (end > 0 && raw[end - 1] === 0) end -= 1;
    return new TextDecoder('utf-8', { fatal: false }).decode(raw.subarray(0, end));
  }
}

// ------------------------------------------------------------------ 行为 / 阶段 / 元素

/** 契约 §5 行为枚举 + UI 文案。 */
export const REASONS = Object.freeze([
  { id: 0x01, label: '按时睡觉', delta: 2, icon: '🌙', tone: 'yellow' },
  { id: 0x02, label: '收拾玩具', delta: 1, icon: '🧸', tone: 'mint' },
  { id: 0x04, label: '阅读30分', delta: 2, icon: '📖', tone: 'blue' },
  { id: 0x03, label: '完成作业', delta: 3, icon: '✏️', tone: 'pink' },
  { id: 0x05, label: '帮忙家务', delta: 2, icon: '🧹', tone: 'purple' },
  { id: 0x06, label: '户外运动', delta: 1, icon: '🏃', tone: 'peach' },
]);

export const QUICK_REASONS = REASONS;

export const EXTRA_REASONS = Object.freeze({
  custom: { id: 0x00, label: '自定义分值', delta: 0, icon: '⭐', tone: 'yellow' },
  progress: { id: 0x07, label: '学习进步', delta: 5, icon: '🌟', tone: 'yellow' },
  polite: { id: 0x08, label: '礼貌助人', delta: 2, icon: '💚', tone: 'mint' },
  reward: { id: 0x10, label: '兑换奖励', delta: -10, icon: '🎁', tone: 'pink' },
  deduct: { id: 0x11, label: '扣分', delta: -1, icon: '➖', tone: 'pink' },
  feed: { id: 0x20, label: '喂养宠物', delta: 0, icon: '🐾', tone: 'peach' },
  special: { id: 0xff, label: '特殊奖励', delta: 0, icon: '🎁', tone: 'purple' },
});

const ALL_REASONS = [...Object.values(EXTRA_REASONS), ...REASONS];

export function reasonById(id) {
  return ALL_REASONS.find((reason) => reason.id === id) ?? null;
}

export function reasonLabel(id) {
  return reasonById(id)?.label ?? '其他行为';
}

export function reasonIcon(id) {
  return reasonById(id)?.icon ?? '✨';
}

export const STAGE_LABELS = ['蛋', '幼体', '成长体', '进阶体'];

export function stageLabel(stage) {
  return STAGE_LABELS[stage] ?? '未知';
}

/**
 * 该阶段单次喂养消耗积分（契约 §5）。
 * 蛋／幼体／成长体统一 5 分一次；进阶体不再扣分。
 */
export function feedCost(stage) {
  return stage >= 0 && stage <= 2 ? 5 : 0;
}

/** 该阶段单次喂养增加的经验（温暖值／成长值），与扣分同为 5。 */
export function feedXp(stage) {
  return stage >= 0 && stage <= 2 ? 5 : 0;
}

/**
 * 该阶段进化所需累计经验。
 * 蛋／幼体／成长体分别为 50／100／150：每段 10／20／30 次 × 5 分，
 * 养满三段共 300 分。
 */
export function stageGoal(stage) {
  if (stage === 0) return 50; // 蛋：温暖 0..50，10 次
  if (stage === 1) return 100; // 幼体：温暖 0..100，20 次
  if (stage === 2) return 150; // 成长体：成长 0..150，30 次
  return 0;
}

// ------------------------------------------------------------------ 卡片标题

/** 按 Unicode 码点计字符数（汉字、emoji 都算 1 个字符）。 */
export function titleCharCount(text) {
  return Array.from(String(text ?? '')).length;
}

/**
 * 把用户输入裁剪到卡片可存储的范围：
 * 1. 最多 `maxChars` 个字符（默认 8）；
 * 2. UTF-8 正文不超过 `maxBytes`（默认 24 B，26 B 定长字段中留 NUL 填充）；
 * 3. 字节裁剪只落在完整字符边界，不切出半个 UTF-8 字符。
 *
 * @param {string} text
 * @param {{maxChars?: number, maxBytes?: number}} [limits]
 * @returns {string}
 */
export function clampCardTitle(
  text,
  { maxChars = CARD_TITLE_MAX_CHARS, maxBytes = CARD_TITLE_TEXT_BYTES } = {},
) {
  const chars = Array.from(String(text ?? ''));
  const result = chars.slice(0, maxChars).join('');
  const encoded = new TextEncoder().encode(result);
  if (encoded.length <= maxBytes) return result;

  // 从字节上限处回退：边界后一个字节若是续字节（10xxxxxx），说明切断了
  // 某个多字节字符，一直回退到该字符首字节之前，保证不留下半个字。
  let cut = maxBytes;
  while (cut > 0 && (encoded[cut] & 0xc0) === 0x80) cut -= 1;
  return new TextDecoder('utf-8', { fatal: false }).decode(encoded.subarray(0, cut));
}

/** 编码为 26 B 定长字段：UTF-8 + NUL 填充。 */
export function encodeCardTitle(text) {
  return new ByteWriter().fixedString(clampCardTitle(text), CARD_TITLE_BYTES).toBytes();
}

/** 解码 26 B 标题字段，去掉结尾 NUL；空标题返回 ''，其他字符原样保留。 */
export function decodeCardTitle(bytes) {
  if (!bytes || bytes.length === 0) return '';
  const length = Math.min(bytes.length, CARD_TITLE_BYTES);
  return new ByteReader(bytes).fixedString(length);
}

// ------------------------------------------------------------------ 元素

export const ELEMENT_LABELS = Object.freeze({
  0: '无',
  1: '火系',
  2: '水系',
  3: '雷系',
  4: '草系',
  5: '冰系',
  6: '岩系',
  7: '星系',
});

export function elementLabel(element) {
  return ELEMENT_LABELS[element] ?? '未知';
}

/** 内置宠物：element → 资源路径。 */
export const BUILT_IN_PETS = Object.freeze([
  { id: 101, element: 1, name: '火羽团雀', file: 'pets/fire.pet' },
  { id: 102, element: 2, name: '浪花小鲸', file: 'pets/water.pet' },
  { id: 103, element: 3, name: '紫电小貂', file: 'pets/volt.pet' },
  { id: 104, element: 4, name: '苔藓球宝', file: 'pets/leaf.pet' },
  { id: 105, element: 5, name: '霜尾冰狐', file: 'pets/frost.pet' },
  { id: 106, element: 6, name: '晶背小熊', file: 'pets/stone.pet' },
  { id: 107, element: 7, name: '星屑小灵', file: 'pets/star.pet' },
]);

export function builtInPetByElement(element) {
  return BUILT_IN_PETS.find((pet) => pet.element === element) ?? null;
}

export function builtInPetById(id) {
  return BUILT_IN_PETS.find((pet) => pet.id === id) ?? null;
}

export { crc32, crc32String, pinHash } from './crc32.js';

/** 广播名是否为积分卡。 */
export function looksLikeCardName(name) {
  return String(name ?? '').toUpperCase().startsWith(ADVERTISED_NAME_PREFIX);
}

/** `AIPASS-3F2A` → `3F2A`。 */
export function cardSuffix(name) {
  const upper = String(name ?? '').toUpperCase();
  const index = upper.indexOf(ADVERTISED_NAME_PREFIX);
  if (index < 0) return '';
  return upper.slice(index + ADVERTISED_NAME_PREFIX.length);
}

export function isValidPin(pin) {
  return /^\d{4}$/.test(String(pin));
}

// ------------------------------------------------------------------ STATE

/** STATE 特征值（20 B）解析结果。 */
export class CardState {
  constructor({
    protoVersion = 1,
    bindState = BIND_STATE.UNBOUND,
    totalPoints = 0,
    totalEarned = 0,
    writeCount = 0,
    activePetId = 0,
    petElement = 0,
    petStage = 0,
    growthXp = 0,
  } = {}) {
    this.protoVersion = protoVersion;
    this.bindState = bindState;
    this.totalPoints = totalPoints;
    this.totalEarned = totalEarned;
    this.writeCount = writeCount;
    this.activePetId = activePetId;
    this.petElement = petElement;
    this.petStage = petStage;
    this.growthXp = growthXp;
  }

  static get byteLength() {
    return 20;
  }

  get isBound() {
    return this.bindState !== BIND_STATE.UNBOUND;
  }

  get isAuthenticated() {
    return this.bindState === BIND_STATE.AUTHENTICATED;
  }

  get growthProgress() {
    const goal = stageGoal(this.petStage);
    if (goal <= 0) return 1;
    return Math.min(1, Math.max(0, this.growthXp / goal));
  }

  /** @param {Uint8Array|number[]} data */
  static fromBytes(data) {
    if (!data || data.length < CardState.byteLength) {
      throw new Error(`STATE 长度不足：${data ? data.length : 0} < ${CardState.byteLength}`);
    }
    const reader = new ByteReader(data);
    return new CardState({
      protoVersion: reader.u8(),
      bindState: reader.u8(),
      totalPoints: reader.i32(),
      totalEarned: reader.u32(),
      writeCount: reader.u32(),
      activePetId: reader.u16(),
      petElement: reader.u8(),
      petStage: reader.u8(),
      growthXp: reader.u16(),
    });
  }

  toBytes() {
    return new ByteWriter()
      .u8(this.protoVersion)
      .u8(this.bindState)
      .i32(this.totalPoints)
      .u32(this.totalEarned)
      .u32(this.writeCount)
      .u16(this.activePetId)
      .u8(this.petElement)
      .u8(this.petStage)
      .u16(this.growthXp)
      .toBytes();
  }

  copyWith(patch = {}) {
    return new CardState({ ...this, ...patch });
  }
}

// ------------------------------------------------------------------ HISTORY

/** HISTORY 单条流水（12 B）。 */
export class TxRecord {
  constructor({ index, timestamp, delta, reasonId, meta }) {
    this.index = index >>> 0;
    this.timestamp = timestamp >>> 0;
    this.delta = delta | 0;
    this.reasonId = reasonId & 0xff;
    this.meta = meta & 0xff;
  }

  static get byteLength() {
    return 12;
  }

  static fromBytes(data, offset = 0) {
    if (!data || data.length - offset < TxRecord.byteLength) {
      throw new Error('HISTORY 记录长度不足');
    }
    const reader = new ByteReader(data.subarray(offset, offset + TxRecord.byteLength));
    return new TxRecord({
      index: reader.u32(),
      timestamp: reader.u32(),
      delta: reader.i16(),
      reasonId: reader.u8(),
      meta: reader.u8(),
    });
  }

  toBytes() {
    return new ByteWriter()
      .u32(this.index)
      .u32(this.timestamp)
      .i16(this.delta)
      .u8(this.reasonId)
      .u8(this.meta)
      .toBytes();
  }

  get parentSlot() {
    return (this.meta >> 4) & 0x0f;
  }

  get isFeed() {
    return this.parentSlot === FEED_META_SLOT;
  }

  get isEstimated() {
    return (this.meta & 0x01) !== 0;
  }

  get isPositive() {
    return this.delta >= 0;
  }

  get reasonText() {
    return reasonLabel(this.reasonId);
  }

  get time() {
    return new Date(this.timestamp * 1000);
  }

  get signature() {
    return `${this.timestamp}|${this.delta}|${this.reasonId}|${this.meta}`;
  }
}

/** 把连续字节流拆成 12 B 流水（一个通知可能包含多条）。 */
export function decodeHistoryChunk(bytes) {
  const records = [];
  for (let offset = 0; offset + TxRecord.byteLength <= bytes.length; offset += TxRecord.byteLength) {
    records.push(TxRecord.fromBytes(bytes, offset));
  }
  return records;
}

// ------------------------------------------------------------------ PET_LIST

/** PET_LIST 单条记录（24 B）。 */
export class PetSlotInfo {
  constructor({ slot, used = false, petId = 0, name = '', crc32 = 0, element = 0 }) {
    this.slot = slot;
    this.used = Boolean(used);
    this.petId = petId;
    this.name = name;
    this.crc32 = crc32 >>> 0;
    /** 槽位记录本身不含元素；模拟卡与本地缓存可额外带上，用于 UI 展示。 */
    this.element = element;
  }

  static get recordLength() {
    return 24;
  }

  static get terminator() {
    return 0xff;
  }

  static fromRecord(data, slot = 0) {
    if (!data || data.length < PetSlotInfo.recordLength) return null;
    const reader = new ByteReader(data);
    const used = reader.u8();
    if (used === PetSlotInfo.terminator) return null;
    reader.u8(); // total = 32
    const petId = reader.u16();
    const name = reader.fixedString(16);
    const crc = reader.u32();
    return new PetSlotInfo({ slot, used: used === 1, petId, name, crc32: crc });
  }

  toRecord() {
    return new ByteWriter()
      .u8(this.used ? 1 : 0)
      .u8(PET_SLOT_COUNT)
      .u16(this.petId)
      .fixedString(this.name, 16)
      .u32(this.crc32)
      .toBytes();
  }

  static empty(slot) {
    return new PetSlotInfo({ slot });
  }
}

// ------------------------------------------------------------------ PET_BOOK（卡上 4 槽）

/**
 * 卡上宠物本的一个槽位（PET_BOOK_GET 响应，10 B）。
 * 布局：used u8, active u8, slot u8, pet_id u16, stage u8,
 *      warmth u16, growth_xp u16（全部小端）。
 */
export class PetBookSlot {
  constructor({
    used = false,
    active = false,
    slot = 0,
    petId = 0,
    stage = 0,
    warmth = 0,
    growthXp = 0,
  } = {}) {
    this.used = Boolean(used);
    this.active = Boolean(active);
    this.slot = slot & 0xff;
    this.petId = petId & 0xffff;
    this.stage = stage & 0xff;
    this.warmth = warmth & 0xffff;
    this.growthXp = growthXp & 0xffff;
  }

  static get byteLength() {
    return 10;
  }

  /** @param {Uint8Array|number[]} data */
  static fromBytes(data, fallbackSlot = 0) {
    if (!data || data.length < PetBookSlot.byteLength) {
      throw new Error(`PET_BOOK 槽位数据不足：${data ? data.length : 0} < ${PetBookSlot.byteLength}`);
    }
    const reader = new ByteReader(data);
    const used = reader.u8();
    const active = reader.u8();
    const slot = reader.u8();
    const petId = reader.u16();
    const stage = reader.u8();
    const warmth = reader.u16();
    const growthXp = reader.u16();
    const normalizedSlot =
      slot < PET_BOOK_SLOT_COUNT
        ? slot
        : Number.isInteger(fallbackSlot) && fallbackSlot >= 0 && fallbackSlot < PET_BOOK_SLOT_COUNT
          ? fallbackSlot
          : 0;
    return new PetBookSlot({
      used: used === 1,
      active: active === 1,
      slot: normalizedSlot,
      petId,
      stage,
      warmth,
      growthXp,
    });
  }

  /**
   * 当前阶段的进度值：只有蛋(stage 0)看 warmth，幼体/成长体都用 growth_xp。
   * 固件破壳后会把 warmth 固定为 50，若幼体也读 warmth 会停在满蛋进度。
   */
  get progressValue() {
    return this.stage === 0 ? this.warmth : this.growthXp;
  }

  get progressGoal() {
    return stageGoal(this.stage);
  }

  /** 0..1 的进度比例；进阶体（stage>=3）视为已满。 */
  get progressRatio() {
    if (this.stage >= 3) return 1;
    const goal = this.progressGoal;
    if (goal <= 0) return 1;
    return Math.min(1, Math.max(0, this.progressValue / goal));
  }

  /** 宠物页卡片上的进度文案：各阶段统一显示原始进度 / 目标。 */
  get progressText() {
    if (!this.used) return '';
    if (this.stage >= 3) return '已养满';
    if (this.stage === 0) return `温暖 ${this.warmth} / ${this.progressGoal}`;
    return `成长 ${this.growthXp} / ${this.progressGoal}`;
  }
}

// ------------------------------------------------------------------ CONTROL / XFER

export function buildControlRequest(op, payload = new Uint8Array(0)) {
  return new ByteWriter().u8(op).bytes(payload).toBytes();
}

/** @returns {{op:number,status:number,data:Uint8Array}} */
export function parseControlResponse(bytes) {
  if (!bytes || bytes.length < 2) {
    throw new Error('CONTROL 响应至少 2 字节');
  }
  return {
    op: bytes[0],
    status: bytes[1],
    data: bytes.slice(2),
  };
}

/** PET_XFER 写入帧：`[0x12][offset u32][data]`。 */
export function buildPetXferFrame(offset, data) {
  return new ByteWriter().u8(CONTROL_OP.PET_XFER).u32(offset).bytes(data).toBytes();
}

/** 解析 PET_XFER 回执：`[offset u32][received u32]`。 */
export function parsePetXferAck(bytes) {
  if (!bytes || bytes.length < 8) return null;
  const reader = new ByteReader(bytes);
  const offset = reader.u32();
  const received = reader.u32();
  return { offset, received };
}

/** 把 `.pet` 切成交付给 PET_XFER 的数据块（每块最多 maxData 字节）。 */
export function* petTransferChunks(bytes, maxData = 180) {
  for (let offset = 0; offset < bytes.length; offset += maxData) {
    yield { offset, data: bytes.subarray(offset, Math.min(offset + maxData, bytes.length)) };
  }
}
