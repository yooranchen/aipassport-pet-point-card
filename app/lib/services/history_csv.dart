import 'dart:convert';
import 'dart:typed_data';

import '../models/tx_record.dart';

/// 积分明细 CSV 表头（家长侧导出，非固件契约）。
const List<String> historyCsvHeader = <String>[
  '序号',
  '时间',
  '事项',
  '分值',
  '操作人',
  '是否估算',
];

/// UTF-8 BOM：Excel / WPS 靠它识别中文，否则会按 GBK 解码变乱码。
const List<int> utf8Bom = <int>[0xEF, 0xBB, 0xBF];

/// CSV 行分隔符用 CRLF，Windows 版 Excel 打开更稳。
const String csvLineEnding = '\r\n';

String _two(int value) => value.toString().padLeft(2, '0');

/// `YYYY-MM-DD HH:mm:ss`（本地时区，与家长看到的卡片时间一致）。
String formatCsvTimestamp(DateTime time) =>
    '${time.year}-${_two(time.month)}-${_two(time.day)} '
    '${_two(time.hour)}:${_two(time.minute)}:${_two(time.second)}';

/// 单元格转义：含逗号、引号、换行或首尾空格时用双引号包裹，内部引号翻倍。
String escapeCsvField(String value, {String delimiter = ','}) {
  final needsQuote = value.contains(delimiter) ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r') ||
      value != value.trim();
  if (!needsQuote) return value;
  return '"${value.replaceAll('"', '""')}"';
}

/// 一条流水 → 一行 CSV（不含换行符）。
String historyCsvRow(
  TxRecord record, {
  required int serial,
  required String operatorName,
}) {
  return <String>[
    '$serial',
    formatCsvTimestamp(record.time),
    record.reasonLabel,
    '${record.delta}',
    operatorName,
    record.isEstimated ? '是' : '否',
  ].map(escapeCsvField).join(',');
}

/// 生成 CSV 文本（不含 BOM、不含末尾换行符后的空行）。
///
/// 记录按时间正序（最早在前）排列，[serial] 从 1 开始；同秒记录按卡片索引升序。
String buildHistoryCsvText(
  List<TxRecord> records, {
  required String Function(TxRecord record) nameOf,
}) {
  final sorted = List<TxRecord>.of(records)
    ..sort((a, b) {
      final byTime = a.timestamp.compareTo(b.timestamp);
      return byTime != 0 ? byTime : a.index.compareTo(b.index);
    });
  final lines = <String>[
    historyCsvHeader.map(escapeCsvField).join(','),
    for (var i = 0; i < sorted.length; i++)
      historyCsvRow(sorted[i], serial: i + 1, operatorName: nameOf(sorted[i])),
  ];
  return lines.join(csvLineEnding);
}

/// 生成可直接写文件的字节：UTF-8 BOM + CSV 正文（CRLF）。
Uint8List encodeHistoryCsv(
  List<TxRecord> records, {
  required String Function(TxRecord record) nameOf,
  bool withBom = true,
}) {
  final text = buildHistoryCsvText(records, nameOf: nameOf);
  final body = utf8.encode(text);
  if (!withBom) return Uint8List.fromList(body);
  return Uint8List.fromList(<int>[...utf8Bom, ...body]);
}

/// 导出文件名：`积分明细-2026-12-19-1530.csv`（不含冒号等非法字符）。
String historyCsvFileName(DateTime now) {
  final date = '${now.year}-${_two(now.month)}-${_two(now.day)}';
  final time = '${_two(now.hour)}${_two(now.minute)}';
  return '积分明细-$date-$time.csv';
}
