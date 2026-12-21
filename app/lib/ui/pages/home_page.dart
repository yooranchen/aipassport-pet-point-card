import 'package:flutter/material.dart';

import '../../core/protocol.dart';
import '../../services/card_controller.dart';
import '../../theme/app_theme.dart';
import '../widgets/connection_status_bar.dart';
import '../widgets/primary_button.dart';
import '../widgets/pixel_pet.dart';

/// 首页：卡片状态 + 大号积分 + 像素宠物 + 本周/累计 + 去加分。
class HomePage extends StatelessWidget {
  const HomePage({
    super.key,
    required this.controller,
    required this.onAdd,
    required this.onSettings,
    required this.onFeedback,
  });

  final CardController controller;
  final VoidCallback onAdd;
  final VoidCallback onSettings;
  final VoidCallback onFeedback;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return SafeArea(
          bottom: false,
          child: Column(
            children: <Widget>[
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      ConnectionStatusBar(
                        controller: controller,
                        onSettings: onSettings,
                      ),
                      const SizedBox(height: 6),
                      _ScoreHeader(controller: controller),
                      const SizedBox(height: 14),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: _StatCard(
                              label: '本周',
                              value: '+${controller.weeklyEarned}',
                              highlight: true,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _StatCard(
                              label: '累计',
                              value: '${controller.totalEarned}',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 22),
                      PrimaryButton(
                        label: controller.isAuthenticated ? '去加分' : '解锁后加分',
                        onPressed: onAdd,
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          const Icon(Icons.check_circle,
                              size: 14, color: AppColors.mint),
                          const SizedBox(width: 6),
                          Text(
                            controller.isAuthenticated
                                ? '已与卡片同步 · ${controller.parent?.displayName ?? '家长'}'
                                : '已连接，等待解锁',
                            style: AppTheme.hint.copyWith(fontSize: 12),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              // 固定在首页底部（不随内容滚动），任何屏幕高度下都不用滚动就能看到。
              Center(
                child: TextButton.icon(
                  key: const ValueKey<String>('home-feedback-button'),
                  onPressed: onFeedback,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(
                    Icons.mark_email_unread_outlined,
                    size: 16,
                    color: AppColors.orangeDark,
                  ),
                  label: const Text(
                    '意见反馈',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.orangeDark,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ScoreHeader extends StatelessWidget {
  const _ScoreHeader({required this.controller});

  final CardController controller;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 320,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.topCenter,
        children: <Widget>[
          Positioned(
            left: 0,
            right: 0,
            top: 46,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(26),
              child: Container(
                height: 268,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  boxShadow: AppTheme.cardShadow,
                ),
                child: Stack(
                  children: <Widget>[
                    const Positioned.fill(
                      child: IgnorePointer(
                          child: CustomPaint(painter: _WavePainter())),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 74, 20, 22),
                      child: Column(
                        children: <Widget>[
                          Text(
                            '${controller.totalPoints}',
                            style: const TextStyle(
                              fontSize: 76,
                              height: 1,
                              fontWeight: FontWeight.w800,
                              color: AppColors.ink,
                              letterSpacing: -2,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '当前积分',
                            style: AppTheme.body.copyWith(
                              color: AppColors.inkSoft,
                              fontSize: 14,
                            ),
                          ),
                          const Spacer(),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              _Chip(
                                text: PetElement.labelOf(controller.petElement),
                              ),
                              const SizedBox(width: 8),
                              _Chip(
                                  text: PetStage.labelOf(controller.petStage)),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            top: 4,
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: AppColors.orange.withValues(alpha: 0.18),
                    blurRadius: 24,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: PixelPet(
                element: controller.petElement,
                stage: controller.petStage,
                size: 112,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.creamDeep,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        text,
        style: const TextStyle(fontSize: 11, color: AppColors.inkSoft),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: AppTheme.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: AppTheme.hint.copyWith(fontSize: 13)),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              color: highlight ? AppColors.orange : AppColors.ink,
            ),
          ),
        ],
      ),
    );
  }
}

/// 卡片底部的柔和波浪。
class _WavePainter extends CustomPainter {
  const _WavePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFFFCEDDA);
    final path = Path()
      ..moveTo(0, size.height * 0.62)
      ..quadraticBezierTo(
        size.width * 0.28,
        size.height * 0.46,
        size.width * 0.52,
        size.height * 0.62,
      )
      ..quadraticBezierTo(
        size.width * 0.78,
        size.height * 0.78,
        size.width,
        size.height * 0.58,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(path, paint);

    final soft = Paint()..color = const Color(0xFFFFF6EA);
    final second = Path()
      ..moveTo(0, size.height * 0.78)
      ..quadraticBezierTo(
        size.width * 0.32,
        size.height * 0.64,
        size.width * 0.6,
        size.height * 0.8,
      )
      ..quadraticBezierTo(
        size.width * 0.82,
        size.height * 0.9,
        size.width,
        size.height * 0.78,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(second, soft);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
