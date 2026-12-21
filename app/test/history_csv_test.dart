import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/tx_record.dart';
import 'package:points_pet_card/services/history_csv.dart';

int _ts(int y, int m, int d, int h, int min, int s) =>
    DateTime(y, m, d, h, min, s).millisecondsSinceEpoch ~/ 1000;

TxRecord rec({
  int index = 0,
  int? ts,
  int delta = 3,
  int reason = Reason.homework,
  int parentSlot = 1,
  bool estimated = false,
}) {
  return TxRecord(
    index: index,
    timestamp: ts ?? _ts(2026, 12, 19, 15, 30, 5),
    delta: delta,
    reasonId: reason,
    meta: ((parentSlot & 0x0F) << 4) | (estimated ? 0x01 : 0x00),
  );
}

String nameOf(TxRecord record) {
  if (record.isFeed) return '卡片喂养';
  switch (record.parentSlot) {
    case 1:
      return '妈妈';
    case 2:
      return '爸爸,家长';
    case 3:
      return '带"引号"的家长';
    default:
      return '家长${record.parentSlot}';
  }
}

void main() {
  group('CSV 单元格转义', () {
    test('普通文本不加引号', () {
      expect(escapeCsvField('完成作业'), '完成作业');
      expect(escapeCsvField('3'), '3');
    });

    test('含逗号 / 引号 / 换行时用双引号包裹并转义内部引号', () {
      expect(escapeCsvField('爸爸,妈妈'), '"爸爸,妈妈"');
      expect(escapeCsvField('带"引号"'), '"带""引号"""');
      expect(escapeCsvField('多行\n备注'), '"多行\n备注"');
      expect(escapeCsvField('回车\r\n结尾'), '"回车\r\n结尾"');
    });

    test('首尾空格也会被保护，避免 Excel 吃掉空格', () {
      expect(escapeCsvField(' 妈妈'), '" 妈妈"');
    });
  });

  group('时间格式', () {
    test('YYYY-MM-DD HH:mm:ss 且补零', () {
      expect(
        formatCsvTimestamp(DateTime(2026, 1, 5, 8, 3, 7)),
        '2026-01-05 08:03:07',
      );
      expect(
        formatCsvTimestamp(DateTime(2026, 12, 19, 15, 30, 5)),
        '2026-12-19 15:30:05',
      );
    });

    test('文件名不含冒号等非法字符', () {
      final name = historyCsvFileName(DateTime(2026, 12, 19, 15, 30, 5));
      expect(name, '积分明细-2026-12-19-1530.csv');
      expect(name.contains(':'), isFalse);
    });
  });

  group('积分明细 CSV 生成', () {
    test('带 UTF-8 BOM，表头为约定列', () {
      final bytes = encodeHistoryCsv(<TxRecord>[], nameOf: nameOf);
      expect(bytes.sublist(0, 3), utf8Bom);
      final text = utf8.decode(bytes.sublist(3));
      expect(text.split(csvLineEnding).first, '序号,时间,事项,分值,操作人,是否估算');
    });

    test('空流水只输出表头', () {
      final text = buildHistoryCsvText(<TxRecord>[], nameOf: nameOf);
      expect(text, '序号,时间,事项,分值,操作人,是否估算');
      expect(text.contains(csvLineEnding), isFalse);
    });

    test('中文不乱码：BOM 之后的正文按 UTF-8 可完整还原', () {
      final bytes = encodeHistoryCsv(
        <TxRecord>[rec(reason: Reason.homework)],
        nameOf: nameOf,
      );
      final text = utf8.decode(bytes.sublist(3));
      expect(text, contains('完成作业'));
      expect(text, contains('妈妈'));
      expect(text, contains('2026-12-19 15:30:05'));
      expect(text, contains('3'));
      expect(text, contains('否'));
    });

    test('逗号 / 引号被正确转义，列数保持 6 列', () {
      final csv = buildHistoryCsvText(
        <TxRecord>[rec(parentSlot: 2), rec(index: 1, parentSlot: 3)],
        nameOf: nameOf,
      );
      final rows = csv.split(csvLineEnding);
      expect(rows.length, 3);
      expect(rows[1], contains('"爸爸,家长"'));
      expect(rows[2], contains('"带""引号""的家长"'));

      // 用 CSV 反解析验证：引号内的逗号不算分隔符。
      for (final row in rows) {
        expect(_splitCsv(row).length, 6, reason: '列数不一致：$row');
      }
    });

    test('按时间正序排列，序号从 1 连续递增', () {
      final csv = buildHistoryCsvText(
        <TxRecord>[
          rec(index: 2, ts: _ts(2026, 12, 19, 18, 0, 0)),
          rec(index: 0, ts: _ts(2026, 12, 18, 9, 0, 0), delta: 2, reason: Reason.sleep),
          rec(index: 1, ts: _ts(2026, 12, 19, 7, 30, 0), delta: -1, reason: Reason.deduct),
        ],
        nameOf: nameOf,
      );
      final rows = csv.split(csvLineEnding).skip(1).toList();
      expect(rows.length, 3);
      expect(rows[0], startsWith('1,2026-12-18 09:00:00,按时睡觉,2,'));
      expect(rows[1], startsWith('2,2026-12-19 07:30:00,扣分,-1,'));
      expect(rows[2], startsWith('3,2026-12-19 18:00:00,完成作业,3,'));
    });

    test('喂养记录显示「喂养宠物」与卡片喂养操作人；估算标记为「是」', () {
      final csv = buildHistoryCsvText(
        <TxRecord>[
          rec(index: 7, reason: Reason.feed, parentSlot: kFeedMetaSlot, delta: -2),
          rec(index: 8, parentSlot: 1, estimated: true),
        ],
        nameOf: nameOf,
      );
      final rows = csv.split(csvLineEnding);
      expect(rows[1], '1,2026-12-19 15:30:05,喂养宠物,-2,卡片喂养,否');
      expect(rows[2], endsWith('是'));
    });

    test('同秒记录按卡片索引稳定排序', () {
      final same = _ts(2026, 12, 19, 10, 0, 0);
      final csv = buildHistoryCsvText(
        <TxRecord>[
          rec(index: 5, ts: same, reason: Reason.tidy),
          rec(index: 4, ts: same, reason: Reason.sleep),
        ],
        nameOf: nameOf,
      );
      final rows = csv.split(csvLineEnding);
      expect(rows[1], contains('按时睡觉'));
      expect(rows[2], contains('收拾玩具'));
    });

    test('withBom=false 时不写 BOM，便于纯文本比对', () {
      final bytes = encodeHistoryCsv(
        <TxRecord>[],
        nameOf: nameOf,
        withBom: false,
      );
      expect(bytes.sublist(0, 3), isNot(utf8Bom));
      expect(utf8.decode(bytes).startsWith('序号'), isTrue);
    });
  });
}

/// 极简 CSV 行解析（仅用于验证转义正确性）。
List<String> _splitCsv(String row) {
  final fields = <String>[];
  final buffer = StringBuffer();
  var inQuotes = false;
  for (var i = 0; i < row.length; i++) {
    final ch = row[i];
    if (ch == '"') {
      if (inQuotes && i + 1 < row.length && row[i + 1] == '"') {
        buffer.write('"');
        i++;
      } else {
        inQuotes = !inQuotes;
      }
    } else if (ch == ',' && !inQuotes) {
      fields.add(buffer.toString());
      buffer.clear();
    } else {
      buffer.write(ch);
    }
  }
  fields.add(buffer.toString());
  return fields;
}
