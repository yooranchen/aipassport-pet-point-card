import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// 4 位密码圆点。
class PinDots extends StatelessWidget {
  const PinDots(
      {super.key, required this.length, this.total = 4, this.error = false});

  final int length;
  final int total;
  final bool error;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List<Widget>.generate(total, (index) {
        final filled = index < length;
        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 12),
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: filled
                ? (error ? AppColors.danger : AppColors.orange)
                : Colors.transparent,
            border: Border.all(
              color: error
                  ? AppColors.danger
                  : (filled ? AppColors.orange : AppColors.inkFaint),
              width: 1.6,
            ),
          ),
          child: filled
              ? const Center(
                  child: SizedBox(
                    width: 6,
                    height: 6,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                )
              : null,
        );
      }),
    );
  }
}

/// 数字键盘：1-9 + 0 + 退格。
class NumericKeypad extends StatelessWidget {
  const NumericKeypad({
    super.key,
    required this.onDigit,
    required this.onBackspace,
    this.enabled = true,
  });

  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final keys = <String>[
      '1',
      '2',
      '3',
      '4',
      '5',
      '6',
      '7',
      '8',
      '9',
      '',
      '0',
      '<'
    ];
    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 1.55,
      children: keys.map((key) {
        if (key.isEmpty) return const SizedBox.shrink();
        final isBackspace = key == '<';
        return GestureDetector(
          onTap: !enabled
              ? null
              : () {
                  if (isBackspace) {
                    onBackspace();
                  } else {
                    onDigit(key);
                  }
                },
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFFF9EEDF),
              borderRadius: BorderRadius.circular(14),
            ),
            alignment: Alignment.center,
            child: isBackspace
                ? const Icon(Icons.backspace_outlined,
                    size: 22, color: AppColors.inkSoft)
                : Text(
                    key,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink,
                    ),
                  ),
          ),
        );
      }).toList(),
    );
  }
}
