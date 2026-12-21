/**
 * 明细分组与 CSV 导出（与 App 端 `history_csv.dart` 完全一致的列与格式）。
 */

import { reasonLabel } from './protocol.js';

export const HISTORY_CSV_HEADER = ['序号', '时间', '事项', '分值', '操作人', '是否估算'];
export const UTF8_BOM = [0xef, 0xbb, 0xbf];
export const CSV_LINE_ENDING = '\r\n';

const WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
const two = (value) => String(value).padStart(2, '0');

/** 本地时区的日期键 `YYYY-MM-DD`。 */
export function dateKey(input) {
  const date = input instanceof Date ? input : new Date(input);
  return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}`;
}

export function startOfLocalDay(input) {
  const date = input instanceof Date ? input : new Date(input);
  return new Date(date.getFullYear(), date.getMonth(), date.getDate());
}

/** 日期标签：今天 / 昨天 / 12月17日 周三。 */
export function dayLabel(key, now = new Date()) {
  const todayKey = dateKey(now);
  const yesterday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
  if (key === todayKey) return '今天';
  if (key === dateKey(yesterday)) return '昨天';
  const [year, month, day] = key.split('-').map(Number);
  const date = new Date(year, month - 1, day);
  const prefix = year === now.getFullYear() ? '' : `${year}年`;
  return `${prefix}${month}月${day}日 ${WEEKDAYS[date.getDay()]}`;
}

export function formatClock(input) {
  const date = input instanceof Date ? input : new Date(input);
  return `${two(date.getHours())}:${two(date.getMinutes())}`;
}

export function formatTimestamp(input) {
  const date = input instanceof Date ? input : new Date(input);
  return `${dateKey(date)} ${two(date.getHours())}:${two(date.getMinutes())}:${two(date.getSeconds())}`;
}

/**
 * 按天倒序分组；组内按时间倒序。
 * @param {import('./protocol.js').TxRecord[]} records
 * @param {Date} now
 */
export function groupHistory(records, now = new Date()) {
  /** @type {Map<string, {key:string,label:string,total:number,records:any[]}>} */
  const map = new Map();
  for (const record of records) {
    const key = dateKey(record.time);
    let group = map.get(key);
    if (!group) {
      group = { key, label: dayLabel(key, now), total: 0, records: [] };
      map.set(key, group);
    }
    group.records.push(record);
    group.total += record.delta;
  }
  const groups = [...map.values()];
  groups.sort((a, b) => (a.key < b.key ? 1 : a.key > b.key ? -1 : 0));
  for (const group of groups) {
    group.records.sort((a, b) => {
      if (b.timestamp !== a.timestamp) return b.timestamp - a.timestamp;
      return b.index - a.index;
    });
  }
  return groups;
}

/** CSV 单元格转义。 */
export function escapeCsvField(value) {
  const text = String(value);
  const needsQuote =
    text.includes(',') ||
    text.includes('"') ||
    text.includes('\n') ||
    text.includes('\r') ||
    text !== text.trim();
  return needsQuote ? `"${text.replaceAll('"', '""')}"` : text;
}

/**
 * 生成 CSV 文本（按时间正序，序号从 1 起）。
 * @param {Array<any>} records
 * @param {{nameOf:(record:any)=>string}} options
 */
export function buildHistoryCsvText(records, { nameOf }) {
  const sorted = [...records].sort((a, b) => {
    if (a.timestamp !== b.timestamp) return a.timestamp - b.timestamp;
    return (a.index ?? 0) - (b.index ?? 0);
  });
  const lines = [HISTORY_CSV_HEADER.map(escapeCsvField).join(',')];
  sorted.forEach((record, i) => {
    lines.push(
      [
        String(i + 1),
        formatTimestamp(record.time),
        reasonLabel(record.reasonId),
        String(record.delta),
        nameOf(record),
        record.isEstimated ? '是' : '否',
      ]
        .map(escapeCsvField)
        .join(','),
    );
  });
  return lines.join(CSV_LINE_ENDING);
}

/** 带 UTF-8 BOM 的 CSV 字节，Excel/WPS 打开中文不乱码。 */
export function encodeHistoryCsv(records, { nameOf, withBom = true } = {}) {
  const body = new TextEncoder().encode(buildHistoryCsvText(records, { nameOf }));
  if (!withBom) return body;
  const out = new Uint8Array(UTF8_BOM.length + body.length);
  out.set(UTF8_BOM, 0);
  out.set(body, UTF8_BOM.length);
  return out;
}

/** `积分明细-2026-12-19-1530.csv`。 */
export function historyCsvFileName(now = new Date()) {
  const date = `${now.getFullYear()}-${two(now.getMonth() + 1)}-${two(now.getDate())}`;
  const time = `${two(now.getHours())}${two(now.getMinutes())}`;
  return `积分明细-${date}-${time}.csv`;
}
