import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { CardSession } from '../card-session.js';
import { MockCard } from '../mock-card.js';
import { CardError, CONTROL_OP, STATUS } from '../protocol.js';
import { createMemoryStore } from '../storage.js';

const fireBytes = new Uint8Array(fs.readFileSync(new URL('../pets/fire.pet', import.meta.url)));

class FlakyTransport {
  constructor(inner) {
    this.inner = inner;
    this.failAdd = false;
    this.failReadState = false;
    this.titleStatus = null;
  }

  get isMock() {
    return true;
  }

  get deviceName() {
    return this.inner.deviceName;
  }

  get state() {
    return this.inner.state;
  }

  setHandlers(handlers) {
    this.inner.setHandlers(handlers);
  }

  readState() {
    if (this.failReadState) return Promise.reject(new Error('蓝牙链路中断'));
    return this.inner.readState();
  }

  control(op, payload) {
    if (op === CONTROL_OP.ADD && this.failAdd) {
      return Promise.reject(new Error('蓝牙链路中断'));
    }
    if (op === CONTROL_OP.TITLE_GET && this.titleStatus !== null) {
      return Promise.resolve({ op, status: this.titleStatus, data: new Uint8Array(0) });
    }
    return this.inner.control(op, payload);
  }

  syncHistory(since) {
    return this.inner.syncHistory(since);
  }

  listPets() {
    return this.inner.listPets();
  }

  uploadPet(bytes, onProgress) {
    return this.inner.uploadPet(bytes, onProgress);
  }

  deletePet(petId) {
    return this.inner.deletePet(petId);
  }

  disconnect() {
    return this.inner.disconnect();
  }
}

function makeSession() {
  const clock = () => new Date(2026, 11, 19, 15, 0, 0);
  const transport = new FlakyTransport(new MockCard({ latency: 0, clock }));
  return {
    session: new CardSession({ transport, cardKey: 'demo', store: createMemoryStore(), clock }),
    transport,
  };
}

test('会话：密码错误不改变登录态，正确密码后加载流水与仓库', async () => {
  const { session } = makeSession();
  await session.readState();
  assert.equal(session.isAuthenticated, false);

  const wrong = await session.authenticate('0000', '妈妈');
  assert.equal(wrong.ok, false);
  assert.equal(wrong.status, STATUS.WRONG_PIN);
  assert.equal(session.isAuthenticated, false);

  const ok = await session.authenticate('1234', '妈妈');
  assert.equal(ok.ok, true);
  assert.equal(ok.slot, 1);
  assert.equal(session.isAuthenticated, true);
  assert.equal(session.parent.name, '妈妈');
  assert.equal(session.history.length, session.state.writeCount);
  assert.equal(session.pets.length, 32);
  assert.equal(session.totalPoints, 128);
});

test('会话：加分写入卡片、流水增量同步、操作人可追溯', async () => {
  const { session } = makeSession();
  await session.authenticate('1234', '妈妈');
  const before = session.totalPoints;
  const result = await session.addPoints(0x01, 2);
  assert.equal(result.ok, true);
  assert.equal(result.queued, false);
  assert.equal(session.totalPoints, before + 2);
  const last = session.history.at(-1);
  assert.equal(last.delta, 2);
  assert.equal(last.reasonId, 0x01);
  assert.equal(session.parentNameFor(last), '妈妈');
});

test('会话：链路中断进入待同步队列，恢复后按同一 client_seq 补写', async () => {
  const { session, transport } = makeSession();
  await session.authenticate('1234', '妈妈');
  const before = session.totalPoints;
  transport.failAdd = true;
  const queued = await session.addPoints(0x04, 2);
  assert.equal(queued.queued, true);
  assert.equal(session.pending.length, 1);
  assert.equal(session.totalPoints, before, '待同步时余额先不变');
  assert.equal(session.pendingRecords.length, 1);
  assert.ok(session.pendingRecords[0].time instanceof Date);
  assert.equal(session.pendingRecords[0].pending, true);

  transport.failAdd = false;
  const flushed = await session.flushPending();
  assert.equal(flushed, 1);
  assert.equal(session.pending.length, 0);
  assert.equal(session.totalPoints, before + 2);
  await session.refresh();
  assert.equal(session.history.at(-1).delta, 2);
});

test('会话：喂养消耗积分并推进成长', async () => {
  const { session } = makeSession();
  await session.authenticate('1234', '妈妈');
  const before = session.state;
  const outcome = await session.feed();
  assert.equal(outcome.ok, true);
  assert.equal(outcome.evolved, false);
  assert.equal(outcome.cost, 5);
  assert.equal(session.totalPoints, before.totalPoints - 5);
  assert.equal(session.state.growthXp, before.growthXp + 5);
  assert.equal(session.parentNameFor(session.history.at(-1)), '卡片喂养');
});

test('会话：4 槽宠物本切换/写入与卡片标题读写', async () => {
  const { session } = makeSession();
  await session.authenticate('1234', '妈妈');

  const book = await session.fetchPetBook();
  assert.equal(book.length, 4);
  assert.equal(book[0].used, true);
  assert.equal(book[0].active, true);
  assert.equal(book[0].petId, 101);
  assert.equal(book[1].petId, 104);

  const activeSlot = await session.setActivePetSlot(1);
  assert.equal(activeSlot, 1);
  assert.equal(session.state.activePetId, 104);
  assert.equal(session.petBook[1].active, true);

  const written = await session.setPetBookSlot(3, 106);
  assert.deepEqual(written, { slot: 3, petId: 106 });
  assert.equal(session.petBook[3].used, true);
  assert.equal(session.petBook[3].stage, 0);

  await session.setTitle('小宝的积分卡');
  assert.equal(session.title, '小宝的积分卡');
  assert.equal(session.cardTitle, '小宝的积分卡');
  assert.equal(await session.fetchTitle(), '小宝的积分卡');

  // 超长标题在会话层裁剪到 8 个字符。
  await session.setTitle('一二三四五六七八九');
  assert.equal(session.title, '一二三四五六七八');

  // 空标题时 cardTitle 回退默认文案。
  await session.setTitle('');
  assert.equal(session.title, '');
  assert.equal(session.cardTitle, '我的积分卡');

  // 混合 emoji 超 24 B 时，Web 与模拟卡都截到 7 个汉字，避免显示与卡片不一致。
  await session.setTitle('一二三四五六七😀');
  assert.equal(session.title, '一二三四五六七');
  assert.equal(await session.fetchTitle(), '一二三四五六七');
});

test('会话：槽位写入成功但刷新失败时清空缓存并报错', async () => {
  const { session, transport } = makeSession();
  await session.authenticate('1234', '妈妈');
  await session.fetchPetBook();

  transport.failReadState = true;
  await assert.rejects(
    () => session.setActivePetSlot(1),
    /切换出战成功，但刷新卡片数据失败/,
  );
  assert.equal(session.petBook, null);
  assert.match(session.lastError, /刷新卡片数据失败/);

  transport.failReadState = false;
  await session.fetchPetBook();
  transport.failReadState = true;
  await assert.rejects(
    () => session.setPetBookSlot(3, 106),
    /写入卡槽成功，但刷新卡片数据失败/,
  );
  assert.equal(session.petBook, null);
});

test('会话：标题刷新只把旧固件的 NOT_ALLOWED 当不支持', async () => {
  const { session, transport } = makeSession();
  await session.authenticate('1234', '妈妈');

  session.title = null;
  transport.titleStatus = STATUS.NOT_ALLOWED;
  await session.refresh();
  assert.equal(session.title, '', '旧固件不支持标题时回退默认文案');

  session.title = null;
  transport.titleStatus = STATUS.UNAUTHENTICATED;
  await session.refresh();
  assert.equal(session.title, null, '临时错误保留 null，下次刷新还能重试');
  assert.match(session.lastError, /家长密码/);
});

test('会话：导入 .pet 前先校验，成功后可切宠；当前宠物不可删', async () => {
  const { session } = makeSession();
  await session.authenticate('1234', '妈妈');

  await assert.rejects(() => session.uploadPet(Uint8Array.of(1, 2, 3)), /文件太短|不是有效/);

  const preview = await session.uploadPet(fireBytes);
  assert.equal(preview.petId, 101);
  assert.equal(preview.totalFrames, 24);
  assert.ok(session.pets.some((pet) => pet.petId === 101 && pet.used));

  await session.setActivePet(104);
  assert.equal(session.state.activePetId, 104);
  assert.equal(session.state.petElement, 4);
  assert.equal(session.state.petStage, 0);

  await assert.rejects(() => session.deletePet(104), (error) => {
    assert.ok(error instanceof CardError);
    assert.equal(error.status, STATUS.NOT_ALLOWED);
    return true;
  });

  await session.deletePet(102);
  assert.equal(session.pets.some((pet) => pet.used && pet.petId === 102), false);
});

test('会话：本周与今日统计只累计正分', async () => {
  const { session } = makeSession();
  await session.authenticate('1234', '妈妈');
  assert.ok(session.weeklyEarned() > 0);
  assert.ok(session.todayEarned() > 0);
  await session.addPoints(0x10, -10);
  assert.equal(session.state.totalPoints, 118);
});
