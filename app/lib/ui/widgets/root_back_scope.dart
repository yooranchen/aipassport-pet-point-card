import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/card_controller.dart';

/// 根路由返回拦截：安卓按返回键退出程序前主动断开 BLE 连接，避免链路挂在后台锁住卡片。
///
/// 仅当当前路由处于导航栈根部（`canPop == false`）时拦截并先断开再退出；
/// 非根路由时放行正常返回。
class RootBackScope extends StatefulWidget {
  const RootBackScope({
    super.key,
    required this.controller,
    required this.child,
  });

  final CardController controller;
  final Widget child;

  @override
  State<RootBackScope> createState() => _RootBackScopeState();
}

class _RootBackScopeState extends State<RootBackScope> {
  bool _exiting = false;

  Future<void> _exitApp() async {
    if (_exiting) return;
    _exiting = true;
    try {
      await widget.controller
          .disconnect()
          .timeout(const Duration(milliseconds: 800));
    } on Object {
      // 退出前尽力断开；超时或异常时继续关闭应用，避免卡死返回键。
    }
    await SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    return PopScope(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_exitApp());
      },
      child: widget.child,
    );
  }
}
