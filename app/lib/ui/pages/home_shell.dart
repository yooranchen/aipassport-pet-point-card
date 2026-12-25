import 'package:flutter/material.dart';

import '../../core/app_contact.dart';
import '../../services/card_controller.dart';
import '../../theme/app_theme.dart';
import '../widgets/about_app_dialog.dart';
import '../widgets/card_title_editor.dart';
import '../widgets/root_back_scope.dart';
import 'add_points_page.dart';
import 'connect_page.dart';
import 'feedback_page.dart';
import 'history_page.dart';
import 'home_page.dart';
import 'nfc_page.dart';
import 'pets_page.dart';
import 'pin_page.dart';
import 'reason_deltas_page.dart';

/// 三栏主壳：首页 / 明细 / 宠物，另含设置入口。
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});

  final CardController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  CardController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _controller.refresh();
    });
  }

  Future<void> _openAdd() async {
    if (!_controller.isAuthenticated) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PinPage(
            controller: _controller,
            onAuthenticated: () {},
          ),
        ),
      );
      if (!mounted || !_controller.isAuthenticated) return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AddPointsPage(controller: _controller),
      ),
    );
  }

  Future<void> _switchDevice() async {
    await _controller.disconnect();
    if (!mounted) return;
    await Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => ConnectPage(controller: _controller),
      ),
      (route) => false,
    );
  }

  /// 断开当前卡片并回到连接页，但保留本机偏好（密码、备份码、卡片标题等）。
  ///
  /// 与「切换设备」的区别：切换设备是为了连另一张卡，这里只是把当前链路断掉，
  /// 回到扫描页后仍然可以直接重连同一张卡。
  Future<void> _disconnectCard() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('断开连接？', style: AppTheme.headline),
        content: Text(
          '断开后需要重新靠近卡片连接。积分、流水和宠物成长都已保存在卡片上，不会丢失。',
          style: AppTheme.body,
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('断开'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _controller.disconnect();
    if (!mounted) return;
    await Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => ConnectPage(controller: _controller),
      ),
      (route) => false,
    );
  }

  Future<void> _openTitleEditor() async {
    if (!_controller.isAuthenticated) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PinPage(
            controller: _controller,
            onAuthenticated: () {},
          ),
        ),
      );
      if (!mounted || !_controller.isAuthenticated) return;
    }
    if (!mounted) return;
    await showCardTitleEditor(context, controller: _controller);
  }

  /// 打开意见反馈页（首页底部入口和设置面板入口共用）。
  void _openFeedback() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FeedbackPage(prefs: _controller.prefs),
      ),
    );
  }

  void _openAbout() {
    showAppAboutDialog(context);
  }

  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      // 面板不再限制为屏幕 75% 高：高度由内容决定，超过屏幕时内部列表才滚动，
      // 这样 8 个菜单项在常见屏幕（含 360×640）上不用滚动也能一次看全。
      isScrollControlled: true,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 12),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.divider,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  key: const ValueKey<String>('settings-scroll'),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      ListTile(
                        leading: const Icon(Icons.badge_outlined,
                            color: AppColors.orangeDark),
                        title: const Text('卡片标题'),
                        subtitle: Text(
                          '自定义卡面左上角标题，最多 8 个汉字',
                          style: AppTheme.hint.copyWith(fontSize: 12),
                        ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _openTitleEditor();
                        },
                      ),
                      ListTile(
                        leading:
                            const Icon(Icons.tune, color: AppColors.orangeDark),
                        title: const Text('加分项分值'),
                        subtitle: Text(
                          '自定义每个加分项和兑换奖励的分值',
                          style: AppTheme.hint.copyWith(fontSize: 12),
                        ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => ReasonDeltasPage(
                                controller: _controller,
                              ),
                            ),
                          );
                        },
                      ),
                      ListTile(
                        leading:
                            const Icon(Icons.nfc, color: AppColors.orangeDark),
                        title: const Text('碰一碰设置'),
                        subtitle: Text(
                          _controller.nfcWritten ? '已写入卡片' : '还没写入 NFC 标签',
                          style: AppTheme.hint.copyWith(fontSize: 12),
                        ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => NfcPage(controller: _controller),
                            ),
                          );
                        },
                      ),
                      ListTile(
                        leading:
                            const Icon(Icons.sync, color: AppColors.orangeDark),
                        title: const Text('刷新卡片数据'),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _controller.refresh();
                        },
                      ),
                      ListTile(
                        leading: const Icon(Icons.swap_horiz,
                            color: AppColors.orangeDark),
                        title: const Text('切换设备'),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _switchDevice();
                        },
                      ),
                      ListTile(
                        leading:
                            const Icon(Icons.link_off, color: AppColors.danger),
                        title: const Text('断开连接'),
                        subtitle: Text(
                          _controller.isDemo ? '演示模式无需连接' : '回到扫描页，可重新连接同一张卡',
                          style: AppTheme.hint.copyWith(fontSize: 12),
                        ),
                        enabled: !_controller.isDemo,
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _disconnectCard();
                        },
                      ),
                      ListTile(
                        key: const ValueKey<String>('settings-feedback-tile'),
                        leading: const Icon(Icons.mark_email_unread_outlined,
                            color: AppColors.orangeDark),
                        title: const Text('意见反馈'),
                        subtitle: Text(
                          _controller.prefs.feedbackEmail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.hint.copyWith(fontSize: 12),
                        ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _openFeedback();
                        },
                      ),
                      ListTile(
                        key: const ValueKey<String>('settings-about-tile'),
                        leading: const Icon(Icons.info_outline,
                            color: AppColors.inkSoft),
                        title: const Text('关于'),
                        subtitle: Text(AppContact.versionLabel,
                            style: AppTheme.hint.copyWith(fontSize: 12)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _openAbout();
                        },
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      HomePage(
        controller: _controller,
        onAdd: _openAdd,
        onSettings: _openSettings,
        onFeedback: _openFeedback,
      ),
      HistoryPage(controller: _controller, onSettings: _openSettings),
      PetsPage(controller: _controller, onSettings: _openSettings),
    ];

    return RootBackScope(
      controller: _controller,
      child: Scaffold(
        body: IndexedStack(index: _index, children: pages),
        bottomNavigationBar: _BottomBar(
          index: _index,
          onChanged: (index) => setState(() => _index = index),
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  const _BottomBar({required this.index, required this.onChanged});

  final int index;
  final ValueChanged<int> onChanged;

  static const List<(IconData, IconData, String)> _items =
      <(IconData, IconData, String)>[
    (Icons.home_outlined, Icons.home_rounded, '首页'),
    (Icons.receipt_long_outlined, Icons.receipt_long, '明细'),
    (Icons.pets_outlined, Icons.pets, '宠物'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.cream,
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
      child: SafeArea(
        top: false,
        child: Container(
          height: 62,
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(22),
            boxShadow: AppTheme.cardShadow,
          ),
          child: Row(
            children: <Widget>[
              for (var i = 0; i < _items.length; i++)
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => onChanged(i),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Icon(
                          i == index ? _items[i].$2 : _items[i].$1,
                          size: 22,
                          color: i == index
                              ? AppColors.orange
                              : AppColors.inkFaint,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          _items[i].$3,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight:
                                i == index ? FontWeight.w700 : FontWeight.w500,
                            color: i == index
                                ? AppColors.orange
                                : AppColors.inkFaint,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
