import 'package:flutter/material.dart';

import '../../core/protocol.dart';
import '../../services/card_controller.dart';
import '../../services/reason_deltas.dart';
import '../../theme/app_theme.dart';
import '../widgets/primary_button.dart';
import '../widgets/reason_icon.dart';
import '../widgets/toast.dart';

/// 行为加分页：2×3 行为网格 + 兑换奖励 + 自定义分值。
class AddPointsPage extends StatefulWidget {
  const AddPointsPage({super.key, required this.controller});

  final CardController controller;

  @override
  State<AddPointsPage> createState() => _AddPointsPageState();
}

class _AddPointsPageState extends State<AddPointsPage> {
  late ReasonDeltas _deltas;
  int? _selectedId;
  bool _rewardSelected = false;
  bool _customSelected = false;
  int _customDelta = 1;
  int _presetDelta = 0;

  bool get _presetSelected => _rewardSelected || _selectedId != null;

  @override
  void initState() {
    super.initState();
    _deltas =
        widget.controller.prefs.loadReasonDeltas(widget.controller.cardId);
    _customDelta = _deltas.customLast;
  }

  int get _delta {
    if (_presetSelected) return _presetDelta;
    if (_customSelected) return _customDelta;
    return 0;
  }

  int _shownPresetDelta(int reasonId) {
    if (_selectedId == reasonId) return _presetDelta;
    if (_rewardSelected && reasonId == Reason.reward) return _presetDelta;
    return _deltas.deltaFor(reasonId);
  }

  Reason get _reason {
    if (_rewardSelected) return Reason.rewardReason;
    if (_customSelected) return Reason.customReason;
    return Reason.byId(_selectedId ?? Reason.custom) ?? Reason.customReason;
  }

  bool get _canConfirm {
    if (widget.controller.busy) return false;
    if (_rewardSelected) return true;
    if (_customSelected) return _customDelta != 0;
    return _selectedId != null;
  }

  String get _confirmLabel {
    if (_rewardSelected) return '确认兑换 ${-_delta} 分';
    if (_customSelected) {
      return _customDelta > 0
          ? '确认加 $_customDelta 分'
          : '确认扣 ${-_customDelta} 分';
    }
    if (_selectedId == null) return '请选择加分行为';
    return '确认加 $_delta 分';
  }

  void _selectBehavior(Reason reason) {
    setState(() {
      _rewardSelected = false;
      _customSelected = false;
      if (_selectedId == reason.id) {
        _selectedId = null;
      } else {
        _selectedId = reason.id;
        _presetDelta = _deltas.deltaFor(reason.id);
      }
    });
  }

  void _selectReward() {
    setState(() {
      _customSelected = false;
      _selectedId = null;
      _rewardSelected = !_rewardSelected;
      if (_rewardSelected) {
        _presetDelta = _deltas.deltaFor(Reason.reward);
      }
    });
  }

  void _bumpPreset(int step) {
    if (!_presetSelected) return;
    final negative = _rewardSelected;
    final min = negative ? -99 : 1;
    final max = negative ? -1 : 99;
    setState(() {
      _presetDelta = (_presetDelta + step).clamp(min, max);
    });
  }

  void _resetPreset() {
    if (!_presetSelected) return;
    final reason = _reason;
    setState(() {
      _presetDelta = reason.delta;
    });
  }

  void _bumpCustom(int step) {
    setState(() {
      _customSelected = true;
      _rewardSelected = false;
      _selectedId = null;
      if (step < 0) {
        // 跨零不停在 0：+1 再减直接跳回上次记住的负值。
        _customDelta = _customDelta == 1
            ? _deltas.customNeg
            : (_customDelta - 1).clamp(-99, 99);
      } else {
        // -1 再加直接跳回上次记住的正值。
        _customDelta = _customDelta == -1
            ? _deltas.customPos
            : (_customDelta + 1).clamp(-99, 99);
      }
    });
  }

  /// 根据本次实际加分/扣分的项目决定写入哪一份记忆。
  ///
  /// 不能用 `_presetSelected`/`_customSelected`：`_confirm()` 等待卡片响应期间
  /// 用户仍可能点别的格子，回来再读选择态就会写错位置。
  ReasonDeltas _deltasFor(Reason reason, int delta) {
    if (reason.id == Reason.custom) {
      if (delta > 0) return _deltas.withCustom(pos: delta, last: delta);
      return _deltas.withCustom(neg: delta, last: delta);
    }
    return _deltas.withPreset(reason.id, delta);
  }

  Future<void> _confirm() async {
    final reason = _reason;
    final delta = _delta;
    final ok = await widget.controller.addPoints(reason, delta);
    if (!mounted) return;
    if (!ok) {
      showToast(context, widget.controller.lastError ?? '加分失败，请重试');
      return;
    }
    // 卡片写入成功后才记住本次分值；失败不写配置。
    final next = _deltasFor(reason, delta);
    await widget.controller.prefs
        .saveReasonDeltas(widget.controller.cardId, next);
    if (!mounted) return;
    showToast(
      context,
      delta >= 0 ? '已为宝宝加 $delta 分' : '已扣 ${-delta} 分，卡片已同步',
      success: true,
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            PageHeader(
              title: '给宝贝加分',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            Expanded(
              child: AnimatedBuilder(
                animation: widget.controller,
                builder: (context, _) {
                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                    child: Column(
                      children: <Widget>[
                        GridView.count(
                          crossAxisCount: 2,
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 1.06,
                          children: Reason.quickGrid.map((reason) {
                            return _BehaviorTile(
                              reason: reason,
                              delta: _shownPresetDelta(reason.id),
                              selected: _selectedId == reason.id,
                              onTap: () => _selectBehavior(reason),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 12),
                        _RewardRow(
                          delta: _shownPresetDelta(Reason.reward),
                          selected: _rewardSelected,
                          onTap: _selectReward,
                        ),
                        const SizedBox(height: 12),
                        _CustomRow(
                          delta: _customDelta,
                          selected: _customSelected,
                          onMinus: () => _bumpCustom(-1),
                          onPlus: () => _bumpCustom(1),
                        ),
                        const SizedBox(height: 8),
                      ],
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: AnimatedBuilder(
                animation: widget.controller,
                builder: (context, _) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (_presetSelected) ...<Widget>[
                        _PresetStepper(
                          delta: _presetDelta,
                          onMinus: () => _bumpPreset(-1),
                          onPlus: () => _bumpPreset(1),
                          onReset: _resetPreset,
                        ),
                        const SizedBox(height: 10),
                      ],
                      PrimaryButton(
                        label: _confirmLabel,
                        enabled: _canConfirm,
                        loading: widget.controller.busy,
                        onPressed: _confirm,
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BehaviorTile extends StatelessWidget {
  const _BehaviorTile({
    required this.reason,
    required this.delta,
    required this.selected,
    required this.onTap,
  });

  final Reason reason;
  final int delta;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: AppColors.tone(reason.tone),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? AppColors.orange : Colors.transparent,
            width: 2,
          ),
          boxShadow: selected
              ? <BoxShadow>[
                  BoxShadow(
                    color: AppColors.orange.withValues(alpha: 0.28),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              reasonIcon(reason.icon),
              size: 24,
              color: reasonIconColor(reason.icon),
            ),
            const Spacer(),
            Text(
              reason.label,
              style: AppTheme.body.copyWith(
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '+$delta',
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: AppColors.mint,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RewardRow extends StatelessWidget {
  const _RewardRow({
    required this.delta,
    required this.selected,
    required this.onTap,
  });

  final int delta;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? AppColors.orange : AppColors.divider,
            width: selected ? 2 : 1,
          ),
          boxShadow: selected
              ? <BoxShadow>[
                  BoxShadow(
                    color: AppColors.orange.withValues(alpha: 0.22),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null,
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: AppColors.pastelPink,
                borderRadius: BorderRadius.circular(12),
              ),
              child:
                  const Icon(Icons.redeem, size: 20, color: AppColors.danger),
            ),
            const SizedBox(width: 12),
            Text(
              '兑换奖励',
              style: AppTheme.body.copyWith(fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            Text(
              '$delta',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: selected ? AppColors.danger : AppColors.inkSoft,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomRow extends StatelessWidget {
  const _CustomRow({
    required this.delta,
    required this.selected,
    required this.onMinus,
    required this.onPlus,
  });

  final int delta;
  final bool selected;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: selected ? AppColors.orange : AppColors.divider,
          width: selected ? 2 : 1,
        ),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppColors.pastelYellow,
              borderRadius: BorderRadius.circular(12),
            ),
            child:
                const Icon(Icons.tune, size: 20, color: AppColors.orangeDark),
          ),
          const SizedBox(width: 12),
          Text(
            '自定义分值',
            style: AppTheme.body.copyWith(fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          _StepButton(
            key: const ValueKey<String>('custom-minus'),
            icon: Icons.remove,
            onTap: onMinus,
          ),
          SizedBox(
            width: 56,
            child: Text(
              '${delta > 0 ? '+' : ''}$delta',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: delta >= 0 ? AppColors.mint : AppColors.danger,
              ),
            ),
          ),
          _StepButton(
            key: const ValueKey<String>('custom-plus'),
            icon: Icons.add,
            onTap: onPlus,
          ),
        ],
      ),
    );
  }
}

class _PresetStepper extends StatelessWidget {
  const _PresetStepper({
    required this.delta,
    required this.onMinus,
    required this.onPlus,
    required this.onReset,
  });

  final int delta;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
      ),
      child: Row(
        children: <Widget>[
          _StepButton(
            key: const ValueKey<String>('preset-minus'),
            icon: Icons.remove,
            onTap: onMinus,
          ),
          Expanded(
            child: Text(
              '${delta > 0 ? '+' : ''}$delta',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: delta < 0 ? AppColors.danger : AppColors.mint,
              ),
            ),
          ),
          _StepButton(
            key: const ValueKey<String>('preset-plus'),
            icon: Icons.add,
            onTap: onPlus,
          ),
          const SizedBox(width: 4),
          GestureDetector(
            key: const ValueKey<String>('preset-reset'),
            onTap: onReset,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Text(
                '恢复默认',
                style: AppTheme.hint.copyWith(fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({super.key, required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: AppColors.creamDeep,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 18, color: AppColors.ink),
      ),
    );
  }
}
