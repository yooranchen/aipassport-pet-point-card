import test from 'node:test';
import assert from 'node:assert/strict';
import { TxRecord } from '../protocol.js';
import {
  CSV_LINE_ENDING,
  UTF8_BOM,
  buildHistoryCsvText,
  dateKey,
  dayLabel,
  encodeHistoryCsv,
  escapeCsvField,
  groupHistory,
  historyCsvFileName,
} from '../history.js';

const NOW = new Date(2026, 11, 19, 15, 30, 0); // 2026-12-19 周六
const ts = (y, m, d, h, min) => Math.floor(new Date(y, m - 1, d, h, min).getTime() / 1000);

const records = [
  new TxRecord({ index: 0, timestamp: ts(2026, 12, 10, 19, 0), delta: 3, reasonId: 0x03, meta: 0x10 }),
  new TxRecord({ index: 1, timestamp: ts(2026, 12, 18, 20, 0), delta: 1, reasonId: 0x02, meta: 0x31 }),
  new TxRecord({ index: 2, timestamp: ts(2026, 12, 19, 8, 0), delta: -10, reasonId: 0x10, meta: 0x20 }),
  new TxRecord({ index: 3, timestamp: ts(2026, 12, 19, 15, 20), delta: 2, reasonId: 0x04, meta: 0x10 }),
];

test('按天倒序分组，组内按时间倒序，并汇总每天净变化', () => {
  const groups = groupHistory(records, NOW);
  assert.equal(groups.length, 3);
  assert.equal(groups[0].label, '今天');
  assert.equal(groups[0].key, '2026-12-19');
  assert.equal(groups[0].total, -8);
  assert.deepEqual(groups[0].records.map((r) => r.index), [3, 2]);

  assert.equal(groups[1].label, '昨天');
  assert.equal(groups[1].total, 1);

  assert.match(groups[2].label, /^12月10日 周/);
  assert.equal(groups[2].total, 3);
});

test('日期键使用本地时区', () => {
  assert.equal(dateKey(new Date(2026, 0, 2, 23, 59)), '2026-01-02');
  assert.equal(dayLabel('2026-12-19', NOW), '今天');
  assert.equal(dayLabel('2026-12-18', NOW), '昨天');
  assert.equal(dayLabel('2025-01-01', NOW), '2025年1月1日 周三');
});

test('CSV 字段转义：逗号、引号、换行与首尾空格', () => {
  assert.equal(escapeCsvField('妈妈'), '妈妈');
  assert.equal(escapeCsvField('妈妈,爸爸'), '"妈妈,爸爸"');
  assert.equal(escapeCsvField('他说"好"'), '"他说""好"""');
  assert.equal(escapeCsvField(' 空格 '), '" 空格 "');
  assert.equal(escapeCsvField('换\n行'), '"换\n行"');
});

test('CSV 正文：表头、时间正序、序号从 1、操作人、是否估算', () => {
  const text = buildHistoryCsvText(records, {
    nameOf: (record) => (record.index === 0 ? '妈妈,张' : '爸爸'),
  });
  const lines = text.split(CSV_LINE_ENDING);
  assert.equal(lines[0], '序号,时间,事项,分值,操作人,是否估算');
  assert.equal(lines.length, 5);
  assert.match(lines[1], /^1,2026-12-10 19:00:00,完成作业,3,"妈妈,张",否$/);
  assert.match(lines[2], /^2,2026-12-18 20:00:00,收拾玩具,1,爸爸,是$/);
  assert.match(lines[3], /^3,2026-12-19 08:00:00,兑换奖励,-10,爸爸,否$/);
  assert.match(lines[4], /^4,2026-12-19 15:20:00,阅读30分,2,爸爸,否$/);
});

test('CSV 字节带 UTF-8 BOM，可被 Excel 正确识别中文', () => {
  const bytes = encodeHistoryCsv(records, { nameOf: () => '妈妈' });
  assert.deepEqual([...bytes.subarray(0, 3)], UTF8_BOM);
  const text = new TextDecoder('utf-8').decode(bytes);
  assert.match(text, /序号/);
  assert.match(text, /阅读30分/);
  const withoutBom = encodeHistoryCsv(records, { nameOf: () => '妈妈', withBom: false });
  assert.notDeepEqual([...withoutBom.subarray(0, 3)], UTF8_BOM);
});

test('导出文件名安全且含日期时间', () => {
  assert.equal(historyCsvFileName(new Date(2026, 11, 19, 15, 30)), '积分明细-2026-12-19-1530.csv');
  assert.equal(historyCsvFileName(new Date(2026, 0, 2, 9, 5)), '积分明细-2026-01-02-0905.csv');
});
