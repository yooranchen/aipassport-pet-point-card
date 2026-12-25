import test from 'node:test';
import assert from 'node:assert/strict';
import {
  ByteReader,
  ByteWriter,
  CardState,
  CONTROL_OP,
  FEED_META_SLOT,
  PetSlotInfo,
  TxRecord,
  buildControlRequest,
  buildPetXferFrame,
  decodeHistoryChunk,
  parseControlResponse,
  parsePetXferAck,
  pinHash,
  petTransferChunks,
  reasonLabel,
  stageGoal,
  feedCost,
  feedXp,
  isValidPin,
  PetBookSlot,
  CARD_TITLE_BYTES,
  CARD_TITLE_MAX_CHARS,
  clampCardTitle,
  encodeCardTitle,
  decodeCardTitle,
  titleCharCount,
} from '../protocol.js';

test('ByteWriter / ByteReader 小端往返', () => {
  const bytes = new ByteWriter()
    .u8(0x12)
    .u16(0x3456)
    .u32(0x789abcde)
    .i16(-2)
    .i32(-123456)
    .toBytes();
  assert.deepEqual([...bytes], [0x12, 0x56, 0x34, 0xde, 0xbc, 0x9a, 0x78, 0xfe, 0xff, 0xc0, 0x1d, 0xfe, 0xff]);
  const reader = new ByteReader(bytes);
  assert.equal(reader.u8(), 0x12);
  assert.equal(reader.u16(), 0x3456);
  assert.equal(reader.u32(), 0x789abcde);
  assert.equal(reader.i16(), -2);
  assert.equal(reader.i32(), -123456);
  assert.equal(reader.remaining, 0);
});

test('定长 UTF-8 字段按字符边界截断并补 0', () => {
  const writer = new ByteWriter().fixedString('妈妈', 6).fixedString('爸爸爸', 6);
  const bytes = writer.toBytes();
  assert.equal(bytes.length, 12);
  const reader = new ByteReader(bytes);
  assert.equal(reader.fixedString(6), '妈妈');
  assert.equal(reader.fixedString(6), '爸爸');
  assert.equal([...bytes.subarray(6, 12)].filter((b) => b === 0).length, 0);
});

test('CardState 20 字节编解码（含负数积分）', () => {
  const state = new CardState({
    protoVersion: 1,
    bindState: 2,
    totalPoints: -12,
    totalEarned: 999,
    writeCount: 42,
    activePetId: 101,
    petElement: 1,
    petStage: 2,
    growthXp: 30,
  });
  const bytes = state.toBytes();
  assert.equal(bytes.length, 20);
  assert.equal(bytes.length, CardState.byteLength);
  const decoded = CardState.fromBytes(bytes);
  assert.equal(decoded.totalPoints, -12);
  assert.equal(decoded.totalEarned, 999);
  assert.equal(decoded.writeCount, 42);
  assert.equal(decoded.activePetId, 101);
  assert.equal(decoded.petStage, 2);
  assert.equal(decoded.growthXp, 30);
  assert.equal(decoded.isAuthenticated, true);
  assert.equal(decoded.growthProgress, 0.2);
  assert.throws(() => CardState.fromBytes(new Uint8Array(19)), /长度不足/);
});

test('TxRecord 12 字节编解码与 meta 语义', () => {
  const record = new TxRecord({
    index: 0,
    timestamp: 1734600000,
    delta: -10,
    reasonId: 0x10,
    meta: 0x31,
  });
  const bytes = record.toBytes();
  assert.equal(bytes.length, 12);
  const decoded = TxRecord.fromBytes(bytes);
  assert.equal(decoded.index, 0);
  assert.equal(decoded.delta, -10);
  assert.equal(decoded.parentSlot, 3);
  assert.equal(decoded.isEstimated, true);
  assert.equal(decoded.isFeed, false);

  const feed = new TxRecord({ index: 9, timestamp: 1, delta: -2, reasonId: 0x20, meta: 0xf0 });
  assert.equal(feed.parentSlot, FEED_META_SLOT);
  assert.equal(feed.isFeed, true);
  assert.equal(feed.isPositive, false);
});

test('HISTORY 一包可拆多条', () => {
  const a = new TxRecord({ index: 0, timestamp: 10, delta: 2, reasonId: 1, meta: 0x10 }).toBytes();
  const b = new TxRecord({ index: 1, timestamp: 11, delta: 1, reasonId: 2, meta: 0x20 }).toBytes();
  const merged = new Uint8Array([...a, ...b]);
  const records = decodeHistoryChunk(merged);
  assert.equal(records.length, 2);
  assert.equal(records[0].index, 0);
  assert.equal(records[1].index, 1);
});

test('PetSlotInfo 24 字节记录往返与结束标记', () => {
  const info = new PetSlotInfo({
    slot: 3,
    used: true,
    petId: 104,
    name: '苔藓球宝',
    crc32: 0xdeadbeef,
  });
  const bytes = info.toRecord();
  assert.equal(bytes.length, 24);
  const parsed = PetSlotInfo.fromRecord(bytes, 3);
  assert.equal(parsed.slot, 3);
  assert.equal(parsed.used, true);
  assert.equal(parsed.petId, 104);
  assert.equal(parsed.name, '苔藓球宝');
  assert.equal(parsed.crc32, 0xdeadbeef);

  assert.equal(PetSlotInfo.fromRecord(Uint8Array.of(0xff, 32), 0), null);
  assert.equal(PetSlotInfo.fromRecord(new Uint8Array(10), 0), null);
});

test('CONTROL 请求 / 响应编解码', () => {
  const payload = new ByteWriter().u16(7).i16(3).toBytes();
  const request = buildControlRequest(CONTROL_OP.ADD, payload);
  assert.deepEqual([...request], [0x03, 0x07, 0x00, 0x03, 0x00]);

  const response = parseControlResponse(Uint8Array.of(0x03, 0x00, 0x40, 0x00, 0x00, 0x00, 0x05));
  assert.equal(response.op, CONTROL_OP.ADD);
  assert.equal(response.status, 0);
  assert.deepEqual([...response.data], [0x40, 0, 0, 0, 5]);
  assert.throws(() => parseControlResponse(Uint8Array.of(1)), /至少 2 字节/);
});

test('PET_XFER 帧与 8 B 回执', () => {
  const frame = buildPetXferFrame(0x12345678, Uint8Array.of(1, 2, 3));
  assert.deepEqual([...frame], [0x12, 0x78, 0x56, 0x34, 0x12, 1, 2, 3]);
  const ack = parsePetXferAck(Uint8Array.of(0x78, 0x56, 0x34, 0x12, 0x80, 0x02, 0, 0));
  assert.equal(ack.offset, 0x12345678);
  assert.equal(ack.received, 0x280);
  assert.equal(parsePetXferAck(new Uint8Array(7)), null);
});

test('PET_XFER 分块默认 180 B 数据且覆盖完整文件', () => {
  const bytes = Uint8Array.from({ length: 1000 }, (_, i) => i & 0xff);
  const chunks = [...petTransferChunks(bytes, 180)];
  assert.equal(chunks.length, 6);
  assert.equal(chunks[0].offset, 0);
  assert.equal(chunks[0].data.length, 180);
  assert.equal(chunks[5].offset, 900);
  assert.equal(chunks[5].data.length, 100);
  const rebuilt = new Uint8Array(1000);
  for (const chunk of chunks) rebuilt.set(chunk.data, chunk.offset);
  assert.deepEqual(rebuilt, bytes);
});

test('行为 / 阶段 / 密码规则', () => {
  assert.equal(reasonLabel(0x01), '按时睡觉');
  assert.equal(reasonLabel(0x03), '完成作业');
  assert.equal(reasonLabel(0x10), '兑换奖励');
  assert.equal(reasonLabel(0x20), '喂养宠物');
  assert.equal(reasonLabel(0x99), '其他行为');
  assert.equal(pinHash('0000'), 0x8fefe893);
  assert.equal(isValidPin('1234'), true);
  assert.equal(isValidPin('123'), false);
  assert.equal(isValidPin('12a4'), false);
  // 新数值：统一 5 分、+5 经验，三段目标分别为 50／100／150（10／20／30 次）。
  assert.equal(feedCost(0), 5);
  assert.equal(feedCost(1), 5);
  assert.equal(feedCost(2), 5);
  assert.equal(feedCost(3), 0);
  assert.equal(feedXp(0), 5);
  assert.equal(feedXp(1), 5);
  assert.equal(feedXp(2), 5);
  assert.equal(feedXp(3), 0);
  assert.equal(stageGoal(0), 50);
  assert.equal(stageGoal(1), 100);
  assert.equal(stageGoal(2), 150);
  assert.equal(stageGoal(3), 0);
});

test('CONTROL_OP 新增宠物本与标题操作码，且不与 0x14 冲突', () => {
  assert.equal(CONTROL_OP.PET_DELETE, 0x14);
  assert.equal(CONTROL_OP.PET_BOOK_GET, 0x15);
  assert.equal(CONTROL_OP.PET_BOOK_SET_ACTIVE, 0x16);
  assert.equal(CONTROL_OP.PET_BOOK_SET_SLOT, 0x17);
  assert.equal(CONTROL_OP.TITLE_SET, 0x18);
  assert.equal(CONTROL_OP.TITLE_GET, 0x19);
});

test('PetBookSlot 10 字节小端解析与进度文案', () => {
  const bytes = new ByteWriter()
    .u8(1) // used
    .u8(1) // active
    .u8(2) // slot
    .u16(105) // pet_id
    .u8(2) // stage = 成长体
    .u16(0) // warmth
    .u16(30) // growth_xp
    .toBytes();
  assert.equal(bytes.length, PetBookSlot.byteLength);
  const slot = PetBookSlot.fromBytes(bytes);
  assert.equal(slot.used, true);
  assert.equal(slot.active, true);
  assert.equal(slot.slot, 2);
  assert.equal(slot.petId, 105);
  assert.equal(slot.stage, 2);
  assert.equal(slot.growthXp, 30);
  assert.equal(slot.progressText, '成长 30 / 150');
  assert.equal(Math.round(slot.progressRatio * 100), 20);

  const egg = PetBookSlot.fromBytes(
    new ByteWriter().u8(1).u8(0).u8(0).u16(101).u8(0).u16(20).u16(20).toBytes(),
  );
  assert.equal(egg.progressText, '温暖 20 / 50');
  assert.equal(Math.round(egg.progressRatio * 100), 40);

  // 幼体(stage 1)看 growth_xp,不能读 warmth —— 破壳后 warmth 固定为 50。
  const baby = PetBookSlot.fromBytes(
    new ByteWriter().u8(1).u8(0).u8(0).u16(102).u8(1).u16(50).u16(35).toBytes(),
  );
  assert.equal(baby.progressValue, 35);
  assert.equal(baby.progressText, '成长 35 / 100');
  assert.equal(Math.round(baby.progressRatio * 100), 35);

  const maxed = PetBookSlot.fromBytes(
    new ByteWriter().u8(1).u8(0).u8(0).u16(101).u8(3).u16(0).u16(0).toBytes(),
  );
  assert.equal(maxed.progressText, '已养满');
  assert.equal(maxed.progressRatio, 1);

  assert.throws(() => PetBookSlot.fromBytes(new Uint8Array(9)), /PET_BOOK/);
});

test('卡片标题：8 字符上限、26 B 定长与 NUL 填充', () => {
  assert.equal(CARD_TITLE_MAX_CHARS, 8);
  assert.equal(CARD_TITLE_BYTES, 26);
  assert.equal(titleCharCount('我的积分卡'), 5);

  const bytes = encodeCardTitle('我的积分卡');
  assert.equal(bytes.length, 26);
  assert.equal(bytes[15], 0, '5 个汉字 15 B 后应是 NUL 填充');
  assert.equal(decodeCardTitle(bytes), '我的积分卡');

  const eight = encodeCardTitle('一二三四五六七八');
  assert.equal(eight.length, 26);
  assert.equal(eight[24], 0, '8 个汉字 24 B，第 25 B 必须是结尾 NUL');
  assert.equal(decodeCardTitle(eight), '一二三四五六七八');

  const nine = encodeCardTitle('一二三四五六七八九');
  assert.equal(decodeCardTitle(nine), '一二三四五六七八');
});

test('卡片标题：UTF-8 字节截断不切半个多字节字符', () => {
  // 8 个 emoji 共 32 B，超过正文上限 24 B：只能保留完整的 6 个（24 B）。
  const emojiTitle = '😀'.repeat(8);
  const clamped = clampCardTitle(emojiTitle);
  assert.equal(clamped, '😀'.repeat(6));
  const decoded = decodeCardTitle(encodeCardTitle(emojiTitle));
  assert.equal(decoded, '😀'.repeat(6));
  assert.ok(!decoded.includes('\uFFFD'), '不能出现半截字符解码出的替换符');

  // 7 个汉字(21 B) + 1 个 emoji(4 B) = 25 B，超过 24 B 上限：
  // 必须回退到完整字符边界，保留 7 个汉字，与固件 POINTS_TITLE_MAX_UTF8 一致。
  const chinesePlusEmoji = encodeCardTitle('一二三四五六七😀');
  assert.equal(decodeCardTitle(chinesePlusEmoji), '一二三四五六七');
  assert.equal(chinesePlusEmoji[21], 0, '7 个汉字后应是 NUL');

  // 中英混合：字符数先截断到 8，字节编码合法。
  const mixed = clampCardTitle('a中b中c中d中e');
  assert.equal(titleCharCount(mixed), 8);
  assert.equal(decodeCardTitle(encodeCardTitle(mixed)), mixed);

  // 空标题往返为空串。
  assert.equal(decodeCardTitle(encodeCardTitle('')), '');
  assert.equal(decodeCardTitle(new Uint8Array(26)), '');

  // 与固件一致：空格属于标题内容，不自动 trim。
  assert.equal(decodeCardTitle(encodeCardTitle('  小宝  ')), '  小宝  ');
});
