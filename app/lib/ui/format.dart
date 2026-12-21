/// 中文日期/时间格式化（不引入 intl，避免多余依赖）。
String two(int value) => value.toString().padLeft(2, '0');

/// `19:20`
String formatTime(DateTime time) => '${two(time.hour)}:${two(time.minute)}';

/// 今天 / 昨天 / 12月16日 / 2025年12月16日
String formatDayLabel(DateTime time, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final start = DateTime(today.year, today.month, today.day);
  final target = DateTime(time.year, time.month, time.day);
  final diff = start.difference(target).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (time.year == today.year) return '${time.month}月${time.day}日';
  return '${time.year}年${time.month}月${time.day}日';
}
