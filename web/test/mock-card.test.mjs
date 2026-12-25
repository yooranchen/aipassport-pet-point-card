import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { MockCard } from '../mock-card.js';
import {
  BIND_STATE,
  ByteReader,
  ByteWriter,
  CONTROL_OP,
  PetSlotInfo,
  STATUS,
  pinHash,
} from '../protocol.js';

const fireBytes = new Uint8Array(fs.readFileSync(new URL('../pets/fire.pet', import.meta.url)));

function authPayload({ pin = '1234', name = '妈妈', registerNew = true, knownSlot = 0 } = {}) {
  return new ByteWriter()
    .u32(pinHash(pin))
    .fixedString(name, 6)
    .u8(registerNew ? 1 : 0)
    .u8(knownSlot)
    .toBytes();
}

function addPayload(seq, delta, reason = 0x03, ts = 1734600000) {
  return new ByteWriter().u16(seq).i16(delta).u8(reason).u32(ts).toBytes();
}

function bindPayload(pin = '1234', name = '妈妈') {
  return new ByteWriter().u32(pinHash(pin)).fixedString(name, 6).toBytes();
}

test('演示卡种子：128 分、7 只宠物、待解锁', () => {
  const card = new MockCard({ latency: 0 });
  const state = card.state;
  assert.equal(state.totalPoints, 128);
  assert.equal(state.totalEarned, 148);
  assert.equal(state.bindState, BIND_STATE.UNAUTHENTICATED);
  assert.equal(state.activePetId, 101);
  assert.equal(state.petElement, 1);
  assert.equal(state.petStage, 1);
  assert.equal(state.growthXp, 20);
  const used = card.petSlots.filter((pet) => pet.used);
  assert.equal(used.length, 7);
  assert.deepEqual(
    used.map((pet) => pet.petId),
    [101, 102, 103, 104, 105, 106, 107],
  );
});

test('BIND：首次设置管理员，重复绑定被拒绝', async () => {
  const card = new MockCard({ seed: false, latency: 0 });
  const response = await card.control(CONTROL_OP.BIND, bindPayload('2468', '妈妈'));
  assert.equal(response.status, STATUS.OK);
  assert.deepEqual([...response.data], [1, 1]);
  assert.equal(card.state.bindState, BIND_STATE.AUTHENTICATED);
  assert.equal(card.parentNames.get(1), '妈妈');

  const again = await card.control(CONTROL_OP.BIND, bindPayload('2468', '爸爸'));
  assert.equal(again.status, STATUS.NOT_ALLOWED);
});

test('AUTH：密码错误 5 次锁 60 秒，解锁后可继续', async () => {
  let now = 1_700_000_000_000;
  const card = new MockCard({ latency: 0, clock: () => new Date(now) });
  for (let i = 0; i < 4; i += 1) {
    const response = await card.control(CONTROL_OP.AUTH, authPayload({ pin: '0000' }));
    assert.equal(response.status, STATUS.WRONG_PIN, `第 ${i + 1} 次`);
  }
  const fifth = await card.control(CONTROL_OP.AUTH, authPayload({ pin: '0000' }));
  assert.equal(fifth.status, STATUS.LOCKED);

  const locked = await card.control(CONTROL_OP.AUTH, authPayload({ pin: '1234' }));
  assert.equal(locked.status, STATUS.LOCKED);

  now += 61_000;
  const unlocked = await card.control(CONTROL_OP.AUTH, authPayload({ pin: '1234', name: '妈妈' }));
  assert.equal(unlocked.status, STATUS.OK);
});

test('AUTH：新设备登记多个槽位，known_slot 能找回自己的槽位', async () => {
  const card = new MockCard({ latency: 0 });
  const first = await card.control(CONTROL_OP.AUTH, authPayload({ name: '姑姑' }));
  assert.equal(first.status, STATUS.OK);
  assert.equal(first.data[0], 4, '妈妈/爸爸/奶奶已占 1~3，新设备应拿 4');
  assert.equal(first.data[1], 0, '非 1 号槽位是成员角色');

  const second = await card.control(CONTROL_OP.AUTH, authPayload({ name: '爷爷' }));
  assert.equal(second.data[0], 5);

  const back = await card.control(
    CONTROL_OP.AUTH,
    authPayload({ name: '姑姑', registerNew: false, knownSlot: 4 }),
  );
  assert.equal(back.status, STATUS.OK);
  assert.equal(back.data[0], 4);
  assert.equal(card.parentNames.get(4), '姑姑');
});

test('ADD：client_seq 幂等、0 起始索引、余额不足拒绝', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));
  const before = card.state;
  const first = await card.control(CONTROL_OP.ADD, addPayload(777, 3, 0x03));
  assert.equal(first.status, STATUS.OK);
  assert.equal(card.state.totalPoints, before.totalPoints + 3);
  assert.equal(card.state.writeCount, before.writeCount + 1);
  assert.equal(card.ledger.at(-1).index, before.writeCount, '流水索引从 0 起');

  const duplicate = await card.control(CONTROL_OP.ADD, addPayload(777, 3, 0x03));
  assert.equal(duplicate.status, STATUS.OK);
  assert.equal(card.state.totalPoints, before.totalPoints + 3);
  assert.equal(card.state.writeCount, before.writeCount + 1);

  const next = await card.control(CONTROL_OP.ADD, addPayload(778, 2, 0x01));
  assert.equal(next.status, STATUS.OK);
  assert.equal(card.state.totalPoints, before.totalPoints + 5);

  const countBefore = card.state.writeCount;
  const poor = await card.control(CONTROL_OP.ADD, addPayload(779, -1000, 0x10));
  assert.equal(poor.status, STATUS.INSUFFICIENT_POINTS);
  assert.equal(card.state.writeCount, countBefore);
});

test('FEED：固定 5 分/次、+5 经验，幼体 20 次、成长体 30 次养满', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));
  assert.equal(card.state.petStage, 1);
  assert.equal(card.state.growthXp, 20);
  assert.equal(card.state.totalPoints, 128);

  const feed = (ts) =>
    card.control(CONTROL_OP.FEED, new ByteWriter().u32(ts).toBytes());

  const first = await feed(1734600000);
  assert.equal(first.status, STATUS.OK);
  assert.equal(card.state.totalPoints, 123);
  assert.equal(card.state.petStage, 1);
  assert.equal(card.state.growthXp, 25);

  const last = card.ledger.at(-1);
  assert.equal(last.reasonId, 0x20);
  assert.equal(last.delta, -5);
  assert.equal(last.parentSlot, 15);

  // 幼体从 20/100 开始，再喂 15 次（共 16 次）到 100 进化。
  for (let i = 0; i < 15; i += 1) {
    const response = await feed(1734600001 + i);
    assert.equal(response.status, STATUS.OK, `第 ${i + 2} 次喂养应成功`);
  }
  assert.equal(card.state.petStage, 2, '幼体 100 经验后进化为成长体');
  assert.equal(card.state.growthXp, 0);
  assert.equal(card.state.totalPoints, 48, '16 次 × 5 分 = 80 分');

  // 余额不足一次喂养时拒绝，且不写流水。
  card.totalPoints = 4;
  const beforeWrites = card.writeCount;
  const poor = await feed(1734600100);
  assert.equal(poor.status, STATUS.INSUFFICIENT_POINTS);
  assert.equal(card.writeCount, beforeWrites);

  // 补足积分后，成长体 30 次养满到进阶体。
  card.totalPoints = 1000;
  for (let i = 0; i < 30; i += 1) {
    const response = await feed(1734600200 + i);
    assert.equal(response.status, STATUS.OK, `成长体第 ${i + 1} 次`);
  }
  assert.equal(card.state.petStage, 3);
  // 与固件一致：满级时 growth_xp 保留成长体目标 150。
  assert.equal(card.state.growthXp, 150);

  const maxed = await feed(1734600300);
  // 与固件一致：满级可互动、不扣分、不记账，仍返回 OK。
  assert.equal(maxed.status, STATUS.OK);

  const brokeCard = new MockCard({ latency: 0 });
  await brokeCard.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));
  brokeCard.totalPoints = 4;
  const broke = await brokeCard.control(
    CONTROL_OP.FEED,
    new ByteWriter().u32(1734600200).toBytes(),
  );
  assert.equal(broke.status, STATUS.INSUFFICIENT_POINTS);
});

test('FEED：蛋阶段 10 次累计 50 温暖破壳，破壳后 warmth 固定为 50', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));
  card.totalPoints = 100;

  const active = await card.control(
    CONTROL_OP.PET_BOOK_SET_ACTIVE,
    new ByteWriter().u8(1).toBytes(),
  );
  assert.equal(active.status, STATUS.OK);
  assert.equal(card.state.petStage, 0);

  const feed = (ts) =>
    card.control(CONTROL_OP.FEED, new ByteWriter().u32(ts).toBytes());
  for (let i = 0; i < 9; i += 1) {
    const response = await feed(1734700000 + i);
    assert.equal(response.status, STATUS.OK, `蛋阶段第 ${i + 1} 次`);
  }
  assert.equal(card.state.petStage, 0);
  assert.equal(card.state.growthXp, 45);

  const hatched = await feed(1734700100);
  assert.equal(hatched.status, STATUS.OK);
  assert.equal(card.state.petStage, 1);
  assert.equal(card.state.growthXp, 0);
  assert.equal(card.state.totalPoints, 50);
  assert.equal(card.petBook[1].warmth, 50);
});

test('PET_BOOK 0x15/0x16/0x17：4 槽读取、出战切换、写入重置', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));

  const get0 = await card.control(
    CONTROL_OP.PET_BOOK_GET,
    new ByteWriter().u8(0).toBytes(),
  );
  assert.equal(get0.status, STATUS.OK);
  assert.equal(get0.data.length, 10);
  const reader0 = new ByteReader(get0.data);
  assert.equal(reader0.u8(), 1, 'used');
  assert.equal(reader0.u8(), 1, 'active');
  assert.equal(reader0.u8(), 0, 'slot');
  assert.equal(reader0.u16(), 101, 'pet_id');
  assert.equal(reader0.u8(), 1, 'stage');
  assert.equal(reader0.u16(), 50, '破壳后 warmth 固定为 50');
  assert.equal(reader0.u16(), 20, 'growth_xp');

  const empty3 = await card.control(
    CONTROL_OP.PET_BOOK_GET,
    new ByteWriter().u8(3).toBytes(),
  );
  assert.equal(empty3.data[0], 0, '第 4 槽为空');

  // 切到槽 1（苔藓球宝，蛋）出战。
  const active = await card.control(
    CONTROL_OP.PET_BOOK_SET_ACTIVE,
    new ByteWriter().u8(1).toBytes(),
  );
  assert.equal(active.status, STATUS.OK);
  assert.equal(new ByteReader(active.data).u8(), 1);
  assert.equal(card.petBook[0].active, 0);
  assert.equal(card.petBook[1].active, 1);
  assert.equal(card.state.activePetId, 104);
  assert.equal(card.state.petStage, 0);

  // 把仓库里的 106 写入空槽 3。
  const write = await card.control(
    CONTROL_OP.PET_BOOK_SET_SLOT,
    new ByteWriter().u8(3).u16(106).toBytes(),
  );
  assert.equal(write.status, STATUS.OK);
  const writeReader = new ByteReader(write.data);
  assert.equal(writeReader.u8(), 3);
  assert.equal(writeReader.u16(), 106);
  assert.equal(card.petBook[3].used, true);
  assert.equal(card.petBook[3].stage, 0);

  // 覆盖已有进度的槽位：进度清零。
  card.petBook[2].stage = 2;
  card.petBook[2].growthXp = 77;
  const overwrite = await card.control(
    CONTROL_OP.PET_BOOK_SET_SLOT,
    new ByteWriter().u8(2).u16(102).toBytes(),
  );
  assert.equal(overwrite.status, STATUS.OK);
  assert.equal(card.petBook[2].petId, 102);
  assert.equal(card.petBook[2].stage, 0);
  assert.equal(card.petBook[2].growthXp, 0);
  assert.equal(card.petBook[2].warmth, 0);

  // pet_id=0 表示清空槽位。
  const cleared = await card.control(
    CONTROL_OP.PET_BOOK_SET_SLOT,
    new ByteWriter().u8(3).u16(0).toBytes(),
  );
  assert.equal(cleared.status, STATUS.OK);
  assert.equal(card.petBook[3].used, false);
  assert.equal(card.petBook[3].petId, 0);

  // 未拥有的宠物 / 非法槽位被拒绝。
  const missing = await card.control(
    CONTROL_OP.PET_BOOK_SET_SLOT,
    new ByteWriter().u8(0).u16(999).toBytes(),
  );
  assert.equal(missing.status, STATUS.NOT_ALLOWED);
  const badSlot = await card.control(
    CONTROL_OP.PET_BOOK_GET,
    new ByteWriter().u8(9).toBytes(),
  );
  assert.equal(badSlot.status, STATUS.NOT_ALLOWED);

  // 未鉴权不能写。
  const locked = new MockCard({ latency: 0 });
  const unauth = await locked.control(
    CONTROL_OP.PET_BOOK_SET_ACTIVE,
    new ByteWriter().u8(0).toBytes(),
  );
  assert.equal(unauth.status, STATUS.UNAUTHENTICATED);
});

test('PET_BOOK 清空当前出战槽：顺延到第一个非空槽（与固件一致）', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));
  assert.equal(card.petBook[0].active, 1);
  assert.equal(card.petBook[0].used, true);

  const cleared = await card.control(
    CONTROL_OP.PET_BOOK_SET_SLOT,
    new ByteWriter().u8(0).u16(0).toBytes(),
  );
  assert.equal(cleared.status, STATUS.OK);

  // 槽 0 已空且不再是出战；应顺延到槽 1（非空）。
  assert.equal(card.petBook[0].used, false);
  assert.equal(card.petBook[0].active, 0);
  const next = card.petBook.findIndex((s) => s.active === 1);
  assert.equal(next, 1, '应顺延到第一个非空槽');
  assert.equal(card.petBook[1].used, true);

  // 0x15 查槽 0：used=0, active=0。
  const slot0 = await card.control(
    CONTROL_OP.PET_BOOK_GET,
    new ByteWriter().u8(0).toBytes(),
  );
  assert.equal(slot0.data[0], 0, 'used');
  assert.equal(slot0.data[1], 0, 'active');
});

test('TITLE 0x18/0x19：26 B 标题写入与读取', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));

  const before = await card.control(CONTROL_OP.TITLE_GET);
  assert.equal(before.status, STATUS.OK);
  assert.equal(before.data.length, 26);
  assert.equal(new ByteReader(before.data).fixedString(26), '');

  const title = '小宝的积分卡';
  const payload = new ByteWriter().fixedString(title, 26).toBytes();
  assert.equal(payload.length, 26);
  const saved = await card.control(CONTROL_OP.TITLE_SET, payload);
  assert.equal(saved.status, STATUS.OK);
  assert.equal(card.cardTitle, title);

  const after = await card.control(CONTROL_OP.TITLE_GET);
  assert.equal(after.data.length, 26);
  assert.equal(new ByteReader(after.data).fixedString(26), title);

  // 清空标题。
  const cleared = await card.control(
    CONTROL_OP.TITLE_SET,
    new ByteWriter().fixedString('', 26).toBytes(),
  );
  assert.equal(cleared.status, STATUS.OK);
  assert.equal(card.cardTitle, '');

  // 未鉴权不能改标题，但允许读（与 PET_LIST 一致）。
  const locked = new MockCard({ latency: 0 });
  const denied = await locked.control(
    CONTROL_OP.TITLE_SET,
    new ByteWriter().fixedString('x', 26).toBytes(),
  );
  assert.equal(denied.status, STATUS.UNAUTHENTICATED);
  const readable = await locked.control(CONTROL_OP.TITLE_GET);
  assert.equal(readable.status, STATUS.OK);
});

test('TITLE 0x18 归一化：截断到 8 字符/24 B、短包可接受、非法 UTF-8 拒绝', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));

  // 9 个汉字 → 截断为 8 个。
  const nine = new ByteWriter().fixedString('一二三四五六七八九', 26).toBytes();
  assert.equal((await card.control(CONTROL_OP.TITLE_SET, nine)).status, STATUS.OK);
  assert.equal(card.cardTitle, '一二三四五六七八');

  // 7 汉字 + 1 emoji = 25 B，按 24 B 字符边界回退到 7 汉字。
  const mixed = new ByteWriter().fixedString('一二三四五六七😀', 26).toBytes();
  assert.equal((await card.control(CONTROL_OP.TITLE_SET, mixed)).status, STATUS.OK);
  assert.equal(card.cardTitle, '一二三四五六七');

  // 短包（不带 26 B 填充）也应接受。
  const shortPayload = new TextEncoder().encode('短标题');
  assert.equal((await card.control(CONTROL_OP.TITLE_SET, shortPayload)).status, STATUS.OK);
  assert.equal(card.cardTitle, '短标题');

  // 非法 UTF-8 → NOT_ALLOWED，且不改原标题。
  const invalid = new Uint8Array([0xff, 0xfe, 0x00]);
  assert.equal((await card.control(CONTROL_OP.TITLE_SET, invalid)).status, STATUS.NOT_ALLOWED);
  assert.equal(card.cardTitle, '短标题');
});

test('PET：列表结束标记、上传、切宠、删除保护', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));

  const listResponse = await card.control(CONTROL_OP.PET_LIST, new Uint8Array(0));
  const reader = new ByteReader(listResponse.data);
  const records = [];
  for (;;) {
    const used = reader.u8();
    if (used === PetSlotInfo.terminator) {
      assert.equal(reader.u8(), 32);
      break;
    }
    reader.skip(1);
    const petId = reader.u16();
    const name = reader.fixedString(16);
    const crc = reader.u32();
    records.push({ used, petId, name, crc });
  }
  assert.equal(records.length, 7);
  assert.equal(records[0].petId, 101);

  const upload = await card.uploadPet(fireBytes);
  assert.equal(upload.petId, 101);
  assert.ok(card.petSlots[0].bytes instanceof Uint8Array);

  const changed = fireBytes.slice();
  changed[6] = 200;
  changed[7] = 0;
  const uploadNew = await card.uploadPet(changed);
  assert.equal(uploadNew.petId, 200);
  assert.equal(card.petSlots.filter((pet) => pet.used).length, 8);

  const deleted = await card.control(
    CONTROL_OP.PET_DELETE,
    new ByteWriter().u16(200).toBytes(),
  );
  assert.equal(deleted.status, STATUS.OK);

  const active = await card.control(
    CONTROL_OP.PET_DELETE,
    new ByteWriter().u16(101).toBytes(),
  );
  assert.equal(active.status, STATUS.NOT_ALLOWED, '当前宠物禁止删除');

  const setPet = await card.control(CONTROL_OP.SET_PET, new ByteWriter().u16(104).toBytes());
  assert.equal(setPet.status, STATUS.OK);
  assert.equal(card.state.activePetId, 104);
  assert.equal(card.state.petElement, 4);
  assert.equal(card.state.petStage, 0);
  assert.equal(card.state.growthXp, 0);

  const water = await card.control(CONTROL_OP.PET_DELETE, new ByteWriter().u16(102).toBytes());
  assert.equal(water.status, STATUS.OK);
  const again = await card.control(CONTROL_OP.PET_DELETE, new ByteWriter().u16(102).toBytes());
  assert.equal(again.status, STATUS.NOT_ALLOWED);
});

test('PET_COMMIT：CRC 不符被拒绝', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));
  const begin = await card.control(
    CONTROL_OP.PET_BEGIN,
    new ByteWriter().u16(300).u32(fireBytes.length).u32(0xdeadbeef).toBytes(),
  );
  assert.equal(begin.status, STATUS.OK);
  for (let offset = 0; offset < fireBytes.length; offset += 200) {
    card._writePetChunk(offset, fireBytes.subarray(offset, offset + 200));
  }
  const commit = await card.control(
    CONTROL_OP.PET_COMMIT,
    new ByteWriter().u16(300).toBytes(),
  );
  assert.equal(commit.status, STATUS.CRC_ERROR);
  assert.equal(card.petSlots.filter((pet) => pet.used).length, 7);
});

test('SYNC_REQ 与 syncHistory 按 0 起始索引增量同步', async () => {
  const card = new MockCard({ latency: 0 });
  await card.control(CONTROL_OP.AUTH, authPayload({ name: '妈妈' }));
  const all = await card.syncHistory(0);
  assert.equal(all.length, card.state.writeCount);
  assert.equal(all[0].index, 0);

  const nothing = await card.syncHistory(card.state.writeCount);
  assert.equal(nothing.length, 0);

  await card.control(CONTROL_OP.ADD, addPayload(900, 2));
  const incremental = await card.syncHistory(all.length);
  assert.equal(incremental.length, 1);
  assert.equal(incremental[0].index, all.length);

  const bindState = await card.control(CONTROL_OP.SYNC_REQ, new ByteWriter().u32(0).toBytes());
  assert.equal(bindState.status, STATUS.OK);
  assert.equal(new ByteReader(bindState.data).u32(), card.state.writeCount);
});

test('RESET_BIND 仅在 30 秒窗口内可用，积分保留', async () => {
  let now = 1_700_000_000_000;
  const card = new MockCard({ latency: 0, clock: () => new Date(now) });
  const before = card.state.totalPoints;
  assert.equal((await card.control(CONTROL_OP.RESET_BIND)).status, STATUS.NOT_ALLOWED);
  card.openResetWindow(30_000);
  const ok = await card.control(CONTROL_OP.RESET_BIND);
  assert.equal(ok.status, STATUS.OK);
  assert.equal(card.state.bindState, BIND_STATE.UNBOUND);
  assert.equal(card.state.totalPoints, before);
  assert.equal(card.parentNames.size, 0);

  now += 1;
  card.openResetWindow(1000);
  now += 2000;
  assert.equal((await card.control(CONTROL_OP.RESET_BIND)).status, STATUS.NOT_ALLOWED);
});
