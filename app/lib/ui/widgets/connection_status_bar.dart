import 'package:flutter/material.dart';

import '../../services/card_controller.dart';
import '../../theme/app_theme.dart';

/// 全局连接状态条：三个 Tab 共用，随时能看出卡片是否还在线。
///
/// 断开时整条可点，直接触发重连，而不是让用户回首页找入口。
class ConnectionStatusBar extends StatelessWidget {
  const ConnectionStatusBar({
    super.key,
    required this.controller,
    required this.onSettings,
  });

  final CardController controller;
  final VoidCallback onSettings;

  Future<void> _reconnect() async {
    if (controller.isDemo) return;
    await controller.reconnectNow();
  }

  @override
  Widget build(BuildContext context) {
    final connected = controller.isConnected;
    final reconnecting = controller.isReconnecting;
    final demo = controller.isDemo;

    final (color, label) = demo
        ? (AppColors.orangeDark, '演示模式')
        : reconnecting
            ? (AppColors.orangeDark, '正在重连…')
            : connected
                ? (AppColors.mint, '已连接')
                : (AppColors.danger, '连接已断开');

    // 三个页面统一显示「状态 · 设备名」：只显示状态时行内会留白，
    // 右侧按钮的位置也会随文字长短跳动。
    final text = '$label · ${controller.cardTitle}';
    final canTap = !connected && !reconnecting && !demo;

    return GestureDetector(
      onTap: canTap ? _reconnect : null,
      behavior: HitTestBehavior.opaque,
      child: Row(
        children: <Widget>[
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          // 用 Expanded 吃掉剩余宽度：文字短时按钮仍贴右，文字长时省略号截断。
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.body.copyWith(
                fontSize: 13,
                color: canTap ? AppColors.danger : AppColors.inkSoft,
                fontWeight: canTap ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
          if (demo) ...<Widget>[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.orangeSoft,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Text(
                '演示',
                style: TextStyle(fontSize: 10, color: AppColors.orangeDark),
              ),
            ),
          ],
          if (canTap) ...<Widget>[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.dangerSoft,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Text(
                '点击重连',
                style: TextStyle(
                  fontSize: 11,
                  color: AppColors.danger,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
          GestureDetector(
            onTap: onSettings,
            behavior: HitTestBehavior.opaque,
            child: const Padding(
              padding: EdgeInsets.all(6),
              child: Icon(Icons.more_horiz, size: 22, color: AppColors.inkSoft),
            ),
          ),
        ],
      ),
    );
  }
}
