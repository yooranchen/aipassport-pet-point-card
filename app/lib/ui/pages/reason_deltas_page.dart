import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/protocol.dart';
import '../../services/card_controller.dart';
import '../../services/reason_deltas.dart';
import '../../theme/app_theme.dart';
import '../widgets/primary_button.dart';
import '../widgets/reason_icon.dart';

/// 加分项分值设置页：6 个行为 + 兑换奖励 + 自定义分值。
class ReasonDeltasPage extends StatefulWidget {
  const ReasonDeltasPage({super.key, required this.controller});

  final CardController controller;

  @override
  State<ReasonDeltasPage> createState() => _ReasonDeltasPageState();
}

class _ReasonDeltasPageState extends State<ReasonDeltasPage> {
  late ReasonDeltas _deltas;

  @override
  void initState() {
    super.initState();
    _deltas =
        widget.controller.prefs.loadReasonDeltas(widget.controller.cardId);
  }

  /// 只比较页面里展示的 +pos / neg；`customLast` 只是预填方向，
  /// 用默认的 -1 扣一次分不该让 +1 / -1 被标成「已修改」。
  bool get _customOverridden =>
      _deltas.customPos != 1 || _deltas.customNeg != -1;

  void _save(ReasonDeltas next) {
    if (next == _deltas) return;
    setState(() => _deltas = next);
    unawaited(
      widget.controller.prefs.saveReasonDeltas(widget.controller.cardId, next),
    );
  }

  void _bumpPreset(Reason reason, int step) {
    final negative = reason.id == Reason.reward;
    final min = negative ? -99 : 1;
    final max = negative ? -1 : 99;
    final current = _deltas.deltaFor(reason.id);
    final next = (current + step).clamp(min, max);
    _save(_deltas.withPreset(reason.id, next));
  }

  void _resetPreset(Reason reason) {
    _save(_deltas.resetPreset(reason.id));
  }

  void _bumpCustomPos(int step) {
    final next = (_deltas.customPos + step).clamp(1, 99);
    _save(_deltas.withCustom(pos: next));
  }

  void _bumpCustomNeg(int step) {
    final next = (_deltas.customNeg + step).clamp(-99, -1);
    _save(_deltas.withCustom(neg: next));
  }

  void _resetCustom() {
    _save(_deltas.withCustom(pos: 1, neg: -1, last: 1));
  }

  Future<void> _confirmResetAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('恢复全部默认？', style: AppTheme.headline),
        content: Text(
          '6 个行为、兑换奖励和自定义分值都会恢复为默认值。',
          style: AppTheme.body,
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认恢复'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _save(_deltas.resetAll());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            PageHeader(
              title: '加分项分值',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Column(
                  children: <Widget>[
                    for (final reason in Reason.quickGrid) ...<Widget>[
                      _PresetDeltaCard(
                        key: ValueKey<String>('reason-row-${reason.id}'),
                        reason: reason,
                        delta: _deltas.deltaFor(reason.id),
                        overridden: _deltas.isOverridden(reason.id),
                        onMinus: () => _bumpPreset(reason, -1),
                        onPlus: () => _bumpPreset(reason, 1),
                        onReset: () => _resetPreset(reason),
                      ),
                      const SizedBox(height: 10),
                    ],
                    _PresetDeltaCard(
                      key: ValueKey<String>('reason-row-${Reason.reward}'),
                      reason: Reason.rewardReason,
                      delta: _deltas.deltaFor(Reason.reward),
                      overridden: _deltas.isOverridden(Reason.reward),
                      onMinus: () => _bumpPreset(Reason.rewardReason, -1),
                      onPlus: () => _bumpPreset(Reason.rewardReason, 1),
                      onReset: () => _resetPreset(Reason.rewardReason),
                    ),
                    const SizedBox(height: 10),
                    _CustomDeltaCard(
                      pos: _deltas.customPos,
                      neg: _deltas.customNeg,
                      overridden: _customOverridden,
                      onPosMinus: () => _bumpCustomPos(-1),
                      onPosPlus: () => _bumpCustomPos(1),
                      onNegMinus: () => _bumpCustomNeg(-1),
                      onNegPlus: () => _bumpCustomNeg(1),
                      onReset: _resetCustom,
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: PrimaryButton(
                label: '恢复全部默认',
                onPressed: _confirmResetAll,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PresetDeltaCard extends StatelessWidget {
  const _PresetDeltaCard({
    super.key,
    required this.reason,
    required this.delta,
    required this.overridden,
    required this.onMinus,
    required this.onPlus,
    required this.onReset,
  });

  final Reason reason;
  final int delta;
  final bool overridden;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final negative = reason.id == Reason.reward;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.tone(reason.tone),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              negative ? Icons.redeem : reasonIcon(reason.icon),
              size: 19,
              color: negative ? AppColors.danger : reasonIconColor(reason.icon),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        reason.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.body.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (overridden) ...<Widget>[
                      const SizedBox(width: 6),
                      const _ModifiedBadge(),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                GestureDetector(
                  key: ValueKey<String>('reason-reset-${reason.id}'),
                  onTap: onReset,
                  behavior: HitTestBehavior.opaque,
                  child: Text(
                    '恢复默认',
                    style: AppTheme.hint.copyWith(
                      fontSize: 12,
                      color: overridden
                          ? AppColors.orangeDark
                          : AppColors.inkFaint,
                    ),
                  ),
                ),
              ],
            ),
          ),
          _StepIconButton(
            key: ValueKey<String>('reason-minus-${reason.id}'),
            icon: Icons.remove,
            onTap: onMinus,
          ),
          SizedBox(
            width: 46,
            child: Text(
              '${delta > 0 ? '+' : ''}$delta',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: negative ? AppColors.danger : AppColors.mint,
              ),
            ),
          ),
          _StepIconButton(
            key: ValueKey<String>('reason-plus-${reason.id}'),
            icon: Icons.add,
            onTap: onPlus,
          ),
        ],
      ),
    );
  }
}

class _CustomDeltaCard extends StatelessWidget {
  const _CustomDeltaCard({
    required this.pos,
    required this.neg,
    required this.overridden,
    required this.onPosMinus,
    required this.onPosPlus,
    required this.onNegMinus,
    required this.onNegPlus,
    required this.onReset,
  });

  final int pos;
  final int neg;
  final bool overridden;
  final VoidCallback onPosMinus;
  final VoidCallback onPosPlus;
  final VoidCallback onNegMinus;
  final VoidCallback onNegPlus;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.pastelYellow,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.tune,
                  size: 19,
                  color: AppColors.orangeDark,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            '自定义分值',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.body.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (overridden) ...<Widget>[
                          const SizedBox(width: 6),
                          const _ModifiedBadge(),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    GestureDetector(
                      key: const ValueKey<String>('custom-reset'),
                      onTap: onReset,
                      behavior: HitTestBehavior.opaque,
                      child: Text(
                        '恢复默认',
                        style: AppTheme.hint.copyWith(
                          fontSize: 12,
                          color: overridden
                              ? AppColors.orangeDark
                              : AppColors.inkFaint,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Text(
                '+$pos / $neg',
                key: const ValueKey<String>('custom-summary'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: _CustomDirectionControl(
                  label: '加分',
                  value: '+$pos',
                  valueColor: AppColors.mint,
                  minusKey: const ValueKey<String>('custom-pos-minus'),
                  plusKey: const ValueKey<String>('custom-pos-plus'),
                  onMinus: onPosMinus,
                  onPlus: onPosPlus,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _CustomDirectionControl(
                  label: '扣分',
                  value: '$neg',
                  valueColor: AppColors.danger,
                  minusKey: const ValueKey<String>('custom-neg-minus'),
                  plusKey: const ValueKey<String>('custom-neg-plus'),
                  onMinus: onNegMinus,
                  onPlus: onNegPlus,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CustomDirectionControl extends StatelessWidget {
  const _CustomDirectionControl({
    required this.label,
    required this.value,
    required this.valueColor,
    required this.minusKey,
    required this.plusKey,
    required this.onMinus,
    required this.onPlus,
  });

  final String label;
  final String value;
  final Color valueColor;
  final Key minusKey;
  final Key plusKey;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
      decoration: BoxDecoration(
        color: AppColors.cream,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              style: AppTheme.hint.copyWith(fontSize: 12),
            ),
          ),
          _StepIconButton(
            key: minusKey,
            icon: Icons.remove,
            onTap: onMinus,
            size: 28,
          ),
          SizedBox(
            width: 38,
            child: Text(
              value,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: valueColor,
              ),
            ),
          ),
          _StepIconButton(
            key: plusKey,
            icon: Icons.add,
            onTap: onPlus,
            size: 28,
          ),
        ],
      ),
    );
  }
}

class _ModifiedBadge extends StatelessWidget {
  const _ModifiedBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: AppColors.orangeSoft,
        borderRadius: BorderRadius.circular(6),
      ),
      child: const Text(
        '已修改',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: AppColors.orangeDark,
        ),
      ),
    );
  }
}

class _StepIconButton extends StatelessWidget {
  const _StepIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.size = 32,
  });

  final IconData icon;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: AppColors.creamDeep,
          borderRadius: BorderRadius.circular(size * 0.3),
        ),
        child: Icon(icon, size: size * 0.56, color: AppColors.ink),
      ),
    );
  }
}
