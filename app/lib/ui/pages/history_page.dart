import 'package:flutter/material.dart';

import '../../core/protocol.dart';
import '../../models/tx_record.dart';
import '../../services/card_controller.dart';
import '../../services/history_csv.dart';
import '../../services/share_service.dart';
import '../../theme/app_theme.dart';
import '../format.dart';
import '../widgets/connection_status_bar.dart';
import '../widgets/reason_icon.dart';
import '../widgets/toast.dart';

/// 积分明细：按今天 / 昨天 / 日期分组，显示家长与同步状态。
class HistoryPage extends StatelessWidget {
  const HistoryPage({
    super.key,
    required this.controller,
    this.onSettings,
  });

  final CardController controller;

  /// 设置入口；从主壳进来时才有。
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final groups = <String, List<TxRecord>>{};
          for (final record in controller.history) {
            final label = formatDayLabel(record.time);
            groups.putIfAbsent(label, () => <TxRecord>[]).add(record);
          }

          return Column(
            children: <Widget>[
              if (onSettings != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 14, 0),
                  child: ConnectionStatusBar(
                    controller: controller,
                    onSettings: onSettings!,
                  ),
                ),
              Padding(
                padding:
                    EdgeInsets.fromLTRB(20, onSettings == null ? 14 : 6, 20, 6),
                child: Row(
                  children: <Widget>[
                    Text('积分明细', style: AppTheme.title),
                    const Spacer(),
                    _ExportCsvButton(controller: controller),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: AppColors.card,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '共 ${controller.history.length} 条',
                        style: AppTheme.hint.copyWith(fontSize: 11),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: groups.isEmpty
                    ? const _EmptyHistory()
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                        children: <Widget>[
                          for (final entry in groups.entries)
                            _DayGroup(
                              label: entry.key,
                              records: entry.value,
                              nameOf: controller.parentNameFor,
                            ),
                          const SizedBox(height: 8),
                          _SyncFooter(
                            error: controller.lastError,
                            synced: controller.isAuthenticated,
                          ),
                        ],
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 右上角「导出」：把当前已同步流水写成带 UTF-8 BOM 的 CSV 再走系统分享。
class _ExportCsvButton extends StatelessWidget {
  const _ExportCsvButton({required this.controller});

  final CardController controller;

  Rect? _origin(BuildContext context) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Future<void> _export(BuildContext context) async {
    final history = controller.history;
    if (history.isEmpty) {
      showToast(context, '还没有可导出的积分记录');
      return;
    }
    try {
      final bytes = encodeHistoryCsv(history, nameOf: controller.parentNameFor);
      final path = await ShareService.writeTempFile(
        historyCsvFileName(DateTime.now()),
        bytes,
        folder: 'csv',
      );
      if (!context.mounted) return;
      await ShareService.shareFiles(
        <String>[path],
        subject: '积分明细 CSV',
        text: '${controller.cardTitle} 共 ${history.length} 条记录，'
            '可用 Excel / WPS 直接打开（已带 UTF-8 BOM，中文不乱码）。',
        origin: _origin(context),
      );
    } on Object catch (error) {
      if (!context.mounted) return;
      showToast(context, '导出失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: () => _export(context),
      icon: const Icon(Icons.ios_share, size: 16),
      label: const Text('导出'),
      style: TextButton.styleFrom(
        foregroundColor: AppColors.orangeDark,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _DayGroup extends StatelessWidget {
  const _DayGroup({
    required this.label,
    required this.records,
    required this.nameOf,
  });

  final String label;
  final List<TxRecord> records;
  final String Function(TxRecord) nameOf;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 2, top: 12, bottom: 6),
          child: Row(
            children: <Widget>[
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: AppColors.orange,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                label,
                style: AppTheme.body.copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
        for (final record in records)
          _RecordTile(record: record, parentName: nameOf(record)),
      ],
    );
  }
}

class _RecordTile extends StatelessWidget {
  const _RecordTile({required this.record, required this.parentName});

  final TxRecord record;
  final String parentName;

  @override
  Widget build(BuildContext context) {
    final reason = Reason.byId(record.reasonId) ?? Reason.customReason;
    final deltaText =
        record.delta >= 0 ? '+${record.delta}' : '${record.delta}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 18,
            height: 56,
            child: Align(
              alignment: Alignment.topCenter,
              child: CustomPaint(
                size: const Size(2, 56),
                painter: _RailPainter(),
              ),
            ),
          ),
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.tone(reason.tone),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              reasonIcon(reason.icon),
              size: 20,
              color: reasonIconColor(reason.icon),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const SizedBox(height: 2),
                Text(
                  record.isFeed ? '喂养宠物' : reason.label,
                  style: AppTheme.body.copyWith(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: <Widget>[
                    Text(
                      formatTime(record.time),
                      style: AppTheme.hint.copyWith(fontSize: 12),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '$parentName${record.isEstimated ? ' · 时间估算' : ''}',
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.hint.copyWith(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              deltaText,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: record.delta >= 0 ? AppColors.mint : AppColors.danger,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RailPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.divider
      ..strokeWidth = 1.4;
    const dash = 3.0;
    const gap = 4.0;
    var y = 0.0;
    while (y < size.height) {
      canvas.drawLine(Offset(1, y), Offset(1, y + dash), paint);
      y += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _SyncFooter extends StatelessWidget {
  const _SyncFooter({required this.error, required this.synced});

  final String? error;
  final bool synced;

  @override
  Widget build(BuildContext context) {
    final ok = synced && error == null;
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          if (ok)
            const Icon(Icons.check, size: 15, color: AppColors.mint)
          else
            const Icon(Icons.sync_problem, size: 15, color: AppColors.inkFaint),
          const SizedBox(width: 6),
          Text(
            ok ? '已与卡片同步' : (error ?? '尚未同步'),
            style: AppTheme.hint.copyWith(fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 72,
            height: 72,
            decoration: const BoxDecoration(
              color: AppColors.creamDeep,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.receipt_long,
                size: 32, color: AppColors.inkFaint),
          ),
          const SizedBox(height: 14),
          const Text('还没有积分记录', style: AppTheme.body),
          const SizedBox(height: 6),
          Text('第一次加分后就出现在这里', style: AppTheme.hint.copyWith(fontSize: 12)),
        ],
      ),
    );
  }
}
