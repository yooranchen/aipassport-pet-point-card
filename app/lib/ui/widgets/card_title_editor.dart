import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/card_title.dart';
import '../../core/protocol.dart';
import '../../services/card_controller.dart';
import '../../theme/app_theme.dart';
import 'toast.dart';

/// 打开「卡片标题」编辑弹窗（0x19 读取 / 0x18 写入）。
///
/// 最多 [kCardTitleMaxChars] 个字符（按 Unicode 字符计，不是 UTF-8 字节数），
/// 保存时由 [CardTitle.encode] 编码为 26 字节定长字段。
Future<bool?> showCardTitleEditor(
  BuildContext context, {
  required CardController controller,
}) {
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => _CardTitleDialog(controller: controller),
  );
}

class _CardTitleDialog extends StatefulWidget {
  const _CardTitleDialog({required this.controller});

  final CardController controller;

  @override
  State<_CardTitleDialog> createState() => _CardTitleDialogState();
}

class _CardTitleDialogState extends State<_CardTitleDialog> {
  final TextEditingController _text = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  CardController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final title = await _controller.fetchTitle();
    if (!mounted) return;
    if (title == null) {
      setState(() {
        _loading = false;
        _loadError = _controller.lastError ?? '读取标题失败';
      });
      return;
    }
    _text.text = title;
    setState(() {
      _loading = false;
      _loadError = null;
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save({bool clear = false}) async {
    if (_saving) return;
    final value = clear ? '' : _text.text;
    final invalid = CardTitle.validate(value);
    if (invalid != null) {
      showToast(context, invalid);
      return;
    }
    setState(() => _saving = true);
    final ok = await _controller.setTitle(value);
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      showToast(
        context,
        clear ? '已恢复默认标题' : '卡片标题已保存',
        success: true,
      );
      Navigator.of(context).pop(true);
    } else {
      showToast(context, _controller.lastError ?? '保存失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final charCount = _text.text.runes.length;
    return AlertDialog(
      backgroundColor: AppColors.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('卡片标题'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          TextField(
            controller: _text,
            enabled: !_loading && !_saving,
            maxLength: kCardTitleMaxChars,
            inputFormatters: <TextInputFormatter>[
              _RuneLimitFormatter(kCardTitleMaxChars),
            ],
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              hintText: kDefaultCardTitle,
              counterText: '$charCount/$kCardTitleMaxChars 字',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AppColors.divider),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AppColors.orange, width: 2),
              ),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Icon(Icons.info_outline,
                  size: 13, color: AppColors.inkFaint),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  '最多 $kCardTitleMaxChars 个汉字；仅支持常用字，'
                  '生僻字可能显示为方框。',
                  style: AppTheme.hint.copyWith(fontSize: 11, height: 1.4),
                ),
              ),
            ],
          ),
          if (_loadError != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              _loadError!,
              style: const TextStyle(fontSize: 11, color: AppColors.danger),
            ),
          ],
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          if (!_loading && charCount == 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '留空保存则卡片显示默认「$kDefaultCardTitle」。',
                style: AppTheme.hint.copyWith(fontSize: 11),
              ),
            ),
        ],
      ),
      actions: <Widget>[
        if (_text.text.isNotEmpty)
          TextButton(
            onPressed: _saving ? null : () => _save(clear: true),
            child:
                const Text('恢复默认', style: TextStyle(color: AppColors.inkSoft)),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
        ),
        FilledButton(
          onPressed: (_loading || _saving) ? null : () => _save(),
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.orange,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                )
              : const Text('保存'),
        ),
      ],
    );
  }
}

/// 按 Unicode 字符（rune）数截断输入，而不是按 UTF-16 代码单元，
/// 避免 emoji 等字符被长度限制切成半个。
class _RuneLimitFormatter extends TextInputFormatter {
  _RuneLimitFormatter(this.maxChars);

  final int maxChars;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (newValue.text.runes.length <= maxChars) return newValue;
    final clipped = CardTitle.clampChars(newValue.text, maxChars: maxChars);
    return TextEditingValue(
      text: clipped,
      selection: TextSelection.collapsed(offset: clipped.length),
      composing: TextRange.empty,
    );
  }
}
