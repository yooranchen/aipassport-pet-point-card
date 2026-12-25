import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/bytes.dart';
import '../core/card_title.dart';
import '../core/protocol.dart';
import '../models/card_state.dart';
import '../models/pet_slot.dart';
import '../models/tx_record.dart';
import 'ble_card_transport.dart';
import 'ble_permission.dart';
import 'card_transport.dart';
import 'history_merge.dart';
import 'mock_card.dart';
import 'pet_assets.dart';
import 'pet_transfer.dart';
import 'preferences.dart';

/// 连接阶段。
enum CardStage { idle, scanning, connecting, ready }

/// 扫描被系统状态挡住时的原因，UI 据此给不同的引导。
enum ScanBlocker {
  /// 缺少蓝牙运行时权限（Android 12+ 的 SCAN/CONNECT，旧系统的定位权限）。
  permission,

  /// 蓝牙开关关着。
  bluetoothOff,

  /// 设备不支持 BLE。
  unsupported,
}

/// 喂养结果。
class FeedOutcome {
  const FeedOutcome({
    required this.evolved,
    required this.stage,
    required this.growthXp,
    required this.cost,
  });

  final bool evolved;
  final int stage;
  final int growthXp;
  final int cost;
}

/// 家长端会话：连接、鉴权、加分、同步、喂养与宠物仓库。
class CardController extends ChangeNotifier {
  CardController({
    required AppPrefs prefs,
    CardScanner Function()? scannerFactory,
    CardTransport Function(DiscoveredCard card)? transportFactory,
  })  : _prefs = prefs,
        _scannerFactory = scannerFactory ?? BleCardScanner.new,
        _transportFactory = transportFactory ?? _bleTransport;

  final AppPrefs _prefs;
  final CardScanner Function() _scannerFactory;
  final CardTransport Function(DiscoveredCard card) _transportFactory;

  static CardTransport _bleTransport(DiscoveredCard card) => BleCardTransport(
        deviceId: card.id,
        deviceName: card.displayName,
      );

  CardStage _stage = CardStage.idle;
  List<DiscoveredCard> _devices = const <DiscoveredCard>[];
  DiscoveredCard? _activeDevice;
  CardTransport? _transport;
  StreamSubscription<List<DiscoveredCard>>? _scanSubscription;
  final List<StreamSubscription<dynamic>> _transportSubscriptions =
      <StreamSubscription<dynamic>>[];

  CardState? _state;
  List<TxRecord> _history = const <TxRecord>[];
  List<PetSlotInfo> _pets = const <PetSlotInfo>[];
  ParentSlot? _parent;
  final Map<int, String> _parentNames = <int, String>{};

  bool _busy = false;
  double? _uploadProgress;
  String? _lastError;
  bool _isDemo = false;
  String _deviceLabel = '';
  /// 卡端自定义标题（0x19 TITLE_GET 回读的卡端实际值，空串表示未设置）。
  String _title = '';
  int _lastSyncedIndex = 0;
  int _clientSeq = 0;
  bool _disposed = false;
  ScanBlocker? _scanBlocker;
  BleAvailability _bleAvailability = BleAvailability.unknown;
  bool _permissionRequested = false;
  bool _reconnecting = false;
  /// 用户主动断开（切换设备、退出）时为 true，用于压住自动重连。
  bool _manualDisconnect = false;

  /// BIND 成功但紧随其后的 AUTH 失败时，记住刚分配的家长槽位；
  /// 同一连接内重试登录可直接用 AUTH(known_slot, register_new=0) 续上，
  /// 避免再次带 register_new=1 让卡片重复分配家长槽。
  final Map<String, int> _pendingBindSlots = <String, int>{};

  // ------------------------------------------------------------- getters

  /// dispose 之后仍可能有异步回调（断开连接、刷新）回到这里，直接丢弃。
  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  CardStage get stage => _stage;

  /// 本机偏好（备份与恢复界面需要读写云函数地址、备份码）。
  AppPrefs get prefs => _prefs;

  /// 当前传输层（调试与测试用；界面不直接依赖）。
  CardTransport? get transport => _transport;

  bool get isScanning => _stage == CardStage.scanning;

  bool get isReady => _stage == CardStage.ready;

  bool get isDemo => _isDemo;

  /// 断开后是否正在静默重连（UI 显示「重连中」）。
  bool get isReconnecting => _reconnecting;

  /// 是否真正持有可用连接（演示模式也算已连接）。
  bool get isConnected => _transport?.isConnected ?? false;

  /// 当前扫描被什么挡住；`null` 表示没有阻塞项。
  ScanBlocker? get scanBlocker => _scanBlocker;

  /// 最近一次查询到的蓝牙可用状态。
  BleAvailability get bleAvailability => _bleAvailability;

  bool get busy => _busy;

  bool get isAuthenticated =>
      _parent != null && (_state?.isAuthenticated ?? false);

  /// 当前手机是否尚未在这张卡上登记过家长槽位（新卡首次绑定，或换新手机首次连已绑定卡）。
  bool get needsCardRegistration {
    final transport = _transport;
    if (transport == null) return false;
    final deviceId = _activeDevice?.id ?? (transport.isMock ? 'mock' : '');
    if (deviceId.isEmpty) return false;
    return !_prefs.isCardRegistered(deviceId);
  }

  List<DiscoveredCard> get devices => _devices;

  DiscoveredCard? get activeDevice => _activeDevice;

  CardState? get cardState => _state;

  List<TxRecord> get history => _history;

  List<PetSlotInfo> get pets => _pets;

  ParentSlot? get parent => _parent;

  Map<int, String> get parentNames =>
      Map<int, String>.unmodifiable(_parentNames);

  double? get uploadProgress => _uploadProgress;

  String? get lastError => _lastError;

  String get deviceLabel => _deviceLabel;

  String get cardTitle => _deviceLabel.isEmpty ? '孩子的积分卡' : _deviceLabel;

  /// 卡端实际存储的自定义标题（0x19 回读值，空串表示未设置）。
  String get savedCardTitle => _title;

  int get totalPoints => _state?.totalPoints ?? 0;

  int get totalEarned => _state?.totalEarned ?? 0;

  bool get isBound => _state?.isBound ?? false;

  int get petStage => _state?.petStage ?? PetStage.egg;

  int get petElement => _state?.petElement ?? PetElement.none;

  int get growthXp => _state?.growthXp ?? 0;

  /// 本周（周一 00:00 起）新增积分。
  int get weeklyEarned {
    final start = weekStart(DateTime.now());
    return _history
        .where((record) => record.delta > 0 && !record.time.isBefore(start))
        .fold<int>(0, (sum, record) => sum + record.delta);
  }

  /// 今日新增积分。
  int get todayEarned {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    return _history
        .where((record) => record.delta > 0 && !record.time.isBefore(start))
        .fold<int>(0, (sum, record) => sum + record.delta);
  }

  /// 按家长汇总（历史页展示「谁加的分」）。
  Map<int, ParentStat> get parentStats =>
      aggregateByParent(_history, names: _parentNames);

  String parentNameFor(TxRecord record) {
    if (record.isFeed) return '卡片喂养';
    return _parentNames[record.parentSlot] ?? '家长${record.parentSlot}';
  }

  // ------------------------------------------------------------- 连接

  /// 首页进入时调用：先确认权限与蓝牙开关，再开始持续扫描。
  ///
  /// 权限申请放在这里而不是 `startScan`，是为了让「重新扫描」按钮不会
  /// 反复弹系统权限框。
  Future<void> ensureScanReady({
    bool restart = false,
    bool allowPermissionRequest = true,
  }) async {
    if (_stage == CardStage.ready || _stage == CardStage.connecting) return;
    // 已经在扫描时保持原样，避免每次回到前台都把列表清空重扫。
    if (_stage == CardStage.scanning && !restart) return;
    final availability = await BlePermissionService.check();
    _bleAvailability = availability;
    switch (availability) {
      case BleAvailability.ready:
        _scanBlocker = null;
        await startScan();
        return;
      case BleAvailability.unauthorized:
        if (allowPermissionRequest && !_permissionRequested) {
          _permissionRequested = true;
          final granted = await BlePermissionService.requestPermissions();
          if (granted) {
            _bleAvailability = BleAvailability.ready;
            _scanBlocker = null;
            await startScan();
            return;
          }
        }
        _scanBlocker = ScanBlocker.permission;
      case BleAvailability.poweredOff:
        _scanBlocker = ScanBlocker.bluetoothOff;
      case BleAvailability.unsupported:
        _scanBlocker = ScanBlocker.unsupported;
      case BleAvailability.unknown:
        // 状态还没拿到时先照常扫描，真出问题会走扫描错误分支。
        _scanBlocker = null;
        await startScan();
        return;
    }
    _stage = CardStage.idle;
    notifyListeners();
  }

  /// 用户从系统设置返回后重新检查：权限给了就直接开始扫描。
  ///
  /// [allowPermissionRequest] 为 `false` 时只回查状态、不弹系统框，
  /// 用于「从系统设置回到前台」这类不该再打扰用户的场景。
  Future<void> recheckBluetooth({bool allowPermissionRequest = true}) async {
    if (_stage == CardStage.ready || _stage == CardStage.connecting) return;
    if (allowPermissionRequest) _permissionRequested = false;
    await ensureScanReady(
      restart: true,
      allowPermissionRequest: allowPermissionRequest,
    );
  }

  /// 用户主动点「授权」：再弹一次系统权限框；仍被拒绝则返回 `false`，
  /// 由 UI 引导去应用设置里手动开启（权限被「不再询问」后系统不再弹框）。
  Future<bool> requestPermissionAgain() async {
    if (_stage == CardStage.ready || _stage == CardStage.connecting) {
      return true;
    }
    final granted = await BlePermissionService.requestPermissions();
    if (!granted) return false;
    _permissionRequested = true;
    _bleAvailability = BleAvailability.ready;
    _scanBlocker = null;
    await startScan();
    return true;
  }

  Future<void> startScan() async {
    if (_stage == CardStage.ready || _stage == CardStage.connecting) return;
    await stopScan(notify: false);
    _devices = const <DiscoveredCard>[];
    _lastError = null;
    _scanBlocker = null;
    _stage = CardStage.scanning;
    notifyListeners();

    final scanner = _scannerFactory();
    _scanSubscription = scanner
        // 首页持续扫描：卡片可能晚开机，不能扫 12 秒就自己停。
        .scan()
        .listen(
      (list) {
        _devices = list;
        notifyListeners();
      },
      onError: (Object error) {
        _lastError = '扫描失败，请检查蓝牙与权限后重试';
        _stage = CardStage.idle;
        notifyListeners();
        debugPrint('scan error: $error');
        // 失败原因可能是权限被回收或蓝牙被关掉，回查一次系统状态再给引导。
        unawaited(_refreshBlockerAfterFailure());
      },
      onDone: () {
        _stage = CardStage.idle;
        notifyListeners();
      },
    );
  }

  Future<void> stopScan({bool notify = true}) async {
    await _scanSubscription?.cancel();
    _scanSubscription = null;
    if (_stage == CardStage.scanning) _stage = CardStage.idle;
    if (notify) notifyListeners();
  }

  /// 扫描报错后回查系统状态，把「为什么扫不到」落到具体阻塞项上。
  Future<void> _refreshBlockerAfterFailure() async {
    final availability = await BlePermissionService.check();
    if (_disposed) return;
    _bleAvailability = availability;
    switch (availability) {
      case BleAvailability.ready:
        // 权限和开关都正常却失败，多半是系统扫描服务临时异常。
        _scanBlocker = null;
      case BleAvailability.unauthorized:
        _scanBlocker = ScanBlocker.permission;
      case BleAvailability.poweredOff:
        _scanBlocker = ScanBlocker.bluetoothOff;
      case BleAvailability.unsupported:
        _scanBlocker = ScanBlocker.unsupported;
      case BleAvailability.unknown:
        _scanBlocker = null;
    }
    notifyListeners();
  }

  Future<bool> connectTo(DiscoveredCard card) async {
    await stopScan(notify: false);
    _stage = CardStage.connecting;
    _lastError = null;
    _deviceLabel = card.displayName;
    notifyListeners();

    final transport = _transportFactory(card);
    // 新的连接意图：解除上一次主动断开留下的抑制标记。
    _manualDisconnect = false;
    try {
      await transport.connect();
      await transport.startNotifications();
    } on Object catch (error) {
      _lastError = error is CardException ? error.message : '连接失败，请靠近卡片后重试';
      _stage = CardStage.idle;
      notifyListeners();
      try {
        await transport.dispose();
      } on Object catch (_) {
        // 连接半途失败时忽略清理异常
      }
      return false;
    }

    _attach(transport);
    _isDemo = false;
    _activeDevice = card;
    _stage = CardStage.ready;
    try {
      _state = await transport.readState();
    } on Object catch (error) {
      debugPrint('read state failed: $error');
    }
    await _prefs.saveDevice(id: card.id, name: card.displayName);
    notifyListeners();
    return true;
  }

  /// 进入演示模式：内存模拟器，无需硬件即可完整走通流程。
  Future<void> enterDemoMode({String? name}) async {
    await stopScan(notify: false);
    _manualDisconnect = false;
    final mock = MockCard(
      deviceName: name ?? '小宝的积分卡',
      latency: const Duration(milliseconds: 140),
    );
    try {
      await mock.connect();
      await mock.startNotifications();
    } on Object catch (error) {
      debugPrint('mock init failed: $error');
    }
    _attach(mock);
    _isDemo = true;
    _deviceLabel = '${mock.deviceName} · 演示模式';
    _stage = CardStage.ready;
    _state = await mock.readState();
    _ingestParentNames();
    notifyListeners();
  }

  void _attach(CardTransport transport) {
    _transport = transport;
    _transportSubscriptions.add(
      transport.stateStream.listen((state) {
        _state = state;
        notifyListeners();
      }),
    );
    _transportSubscriptions.add(
      transport.disconnectStream.listen((_) => _onDisconnected()),
    );
  }

  void _onDisconnected() {
    final lastDevice = _activeDevice;
    final manual = _manualDisconnect;
    _parent = null;
    _stage = CardStage.idle;
    _lastError = '卡片连接已断开';
    notifyListeners();
    // NFC 写入、系统蓝牙弹窗等场景会让链路短暂断开；先静默重连，
    // 失败才真正退回扫描页，避免用户莫名其妙被踢回首页。
    // 用户主动断开（切换设备 / 退出）不重连，否则会把刚断开的链路又拉起来。
    if (!manual &&
        lastDevice != null &&
        !_isDemo &&
        !_reconnecting &&
        !_disposed) {
      unawaited(_autoReconnect(lastDevice));
    }
  }

  Future<void> _autoReconnect(DiscoveredCard device) async {
    if (_reconnecting) return;
    _reconnecting = true;
    // 先把「重连中」推给 UI：下面的清理与退避最长要等 2 秒以上，
    // 不发通知的话状态条会一直停在「连接已断开」。
    notifyListeners();
    try {
      // 先彻底释放旧链路，避免两条 GATT 连接抢同一张卡。
      for (final subscription in _transportSubscriptions) {
        await subscription.cancel();
      }
      _transportSubscriptions.clear();
      final previous = _transport;
      _transport = null;
      if (previous != null) {
        try {
          await previous.dispose();
        } on Object catch (_) {
          // 旧链路已断开时忽略清理异常
        }
      }
      for (var attempt = 0; attempt < 2; attempt++) {
        if (_disposed || _manualDisconnect) return;
        await Future<void>.delayed(
          Duration(milliseconds: attempt == 0 ? 600 : 1500),
        );
        if (_disposed || _manualDisconnect || _stage == CardStage.ready) return;
        final transport = _transportFactory(device);
        try {
          await transport.connect();
          await transport.startNotifications();
          // 连接期间用户可能已主动断开（切换设备）：此时丢弃这条新链路，
          // 否则会把刚断开的连接又挂回来。
          if (_disposed || _manualDisconnect) {
            await transport.dispose();
            return;
          }
          _attach(transport);
          _activeDevice = device;
          _stage = CardStage.ready;
          _lastError = null;
          _state = await transport.readState();
          notifyListeners();
          return;
        } on Object catch (error) {
          debugPrint('auto reconnect failed: $error');
          try {
            await transport.dispose();
          } on Object catch (_) {
            // 重连失败时忽略清理异常
          }
        }
      }
      if (_disposed || _manualDisconnect) return;
      _lastError = '卡片连接已断开，请重新连接';
    } finally {
      _reconnecting = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// 用户手动点「重连」：优先用当前/上次设备立即重连，失败再回扫描页。
  Future<bool> reconnectNow() async {
    if (_stage == CardStage.ready) return true;
    // 已在重连中：等它结束再回报结果，而不是直接返回 false 让用户以为没反应。
    if (_reconnecting) {
      while (_reconnecting && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return _stage == CardStage.ready;
    }
    final device = _activeDevice;
    if (device == null || _isDemo) return false;
    _manualDisconnect = false;
    await _autoReconnect(device);
    return _stage == CardStage.ready;
  }

  /// 碰一碰唤起：按 NFC 里的 MAC 直连，不需要先扫描。
  ///
  /// Android 上 `DiscoveredDevice.id` 就是 BLE 地址，`connectToDevice` 会
  /// 直接用 `getRemoteDevice(mac)` 建链，因此没扫描到广播也能连上。
  Future<bool> connectByMac(String mac) async {
    final normalized = normalizeMac(mac);
    if (normalized.isEmpty || _isDemo) return false;
    if (_stage == CardStage.ready &&
        normalizeMac(_activeDevice?.id ?? '') == normalized) {
      return true;
    }
    // 碰一碰换到另一张卡时先释放旧链路，避免两条 GATT 连接同时挂着。
    if (_stage == CardStage.ready) await disconnect();
    final savedName =
        _prefs.lastDeviceId == normalized ? (_prefs.lastDeviceName ?? '') : '';
    final card = DiscoveredCard(
      id: normalized,
      name: savedName.isNotEmpty ? savedName : advertisedNameForMac(normalized),
      rssi: 0,
    );
    return connectTo(card);
  }

  /// 已保存家长密码时自动鉴权；未绑定卡或没有本地密码返回 `false`。
  Future<bool> authenticateSaved() async {
    final pin = _prefs.pin;
    if (pin == null || pin.length != 4) return false;
    if (!(_state?.isBound ?? false)) return false;
    return authenticate(pin);
  }

  /// 按广播名（`AIPASS-3F2A`）扫描并连接。
  ///
  /// 跨平台路径：iOS 拿不到可复用的 BLE 地址（UUID 每台手机各自生成），
  /// 只能扫到广播名再连；Android 在直连失败时也会回落到这里。
  Future<bool> connectByCardName(
    String cardName, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final target = normalizeCardName(cardName);
    if (target.isEmpty || _isDemo) return false;
    if (_stage == CardStage.ready && this.cardName == target) return true;
    if (_stage == CardStage.ready) await disconnect();

    final card = await _scanUntilCardName(target, timeout);
    if (card == null) {
      _stage = CardStage.idle;
      _lastError = '没找到 $target，请确认卡片已开机并靠近手机';
      notifyListeners();
      return false;
    }
    return connectTo(card);
  }

  /// 扫描到指定广播名为止；超时返回 `null`。扫描期间 [devices] 持续更新。
  Future<DiscoveredCard?> _scanUntilCardName(
    String target,
    Duration timeout,
  ) async {
    await stopScan(notify: false);
    _devices = const <DiscoveredCard>[];
    _lastError = null;
    _scanBlocker = null;
    _stage = CardStage.scanning;
    notifyListeners();

    final completer = Completer<DiscoveredCard?>();
    final subscription = _scannerFactory().scan(timeout: timeout).listen(
      (list) {
        _devices = list;
        notifyListeners();
        if (completer.isCompleted) return;
        for (final device in list) {
          if (normalizeCardName(device.name) == target) {
            completer.complete(device);
            return;
          }
        }
      },
      onError: (Object error) {
        if (!completer.isCompleted) completer.completeError(error);
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete(null);
      },
    );

    try {
      return await completer.future.timeout(timeout, onTimeout: () => null);
    } finally {
      await subscription.cancel();
    }
  }

  Future<void> disconnect() async {
    // 主动断开：先立标记，压住 dispose 链路时触发的自动重连。
    _manualDisconnect = true;
    await stopScan(notify: false);
    for (final subscription in _transportSubscriptions) {
      await subscription.cancel();
    }
    _transportSubscriptions.clear();
    final transport = _transport;
    _transport = null;
    if (transport != null) {
      try {
        await transport.dispose();
      } on Object catch (_) {
        // 断开失败不影响本地状态重置
      }
    }
    _state = null;
    _history = const <TxRecord>[];
    _pets = const <PetSlotInfo>[];
    _parent = null;
    _parentNames.clear();
    _pendingBindSlots.clear();
    _activeDevice = null;
    _deviceLabel = '';
    _isDemo = false;
    _lastSyncedIndex = 0;
    _stage = CardStage.idle;
    notifyListeners();
  }

  // ------------------------------------------------------------- 鉴权

  /// 鉴权失败后尽力刷新本地 STATE；刷新异常只记录日志，不覆盖原始错误。
  ///
  /// readState 是异步的：等待期间可能已经 disconnect()、切换到另一台设备或
  /// 完成了新的鉴权。返回时只有链接仍是发起请求时的那条、且控制器未销毁，
  /// 才允许写回 `_state`，避免过期结果把已清空/更新的状态复活。
  Future<void> _refreshStateQuietly(CardTransport transport) async {
    try {
      final state = await transport.readState();
      if (_disposed || !identical(_transport, transport)) return;
      _state = state;
    } on Object catch (error) {
      debugPrint('read state after auth failure failed: $error');
    }
  }

  /// 首次绑定或再次鉴权；[name] 为家长称呼（≤6 字节 UTF-8）。
  ///
  /// 固件的 BIND(0x01) 只创建/更新家长槽位，不建立鉴权会话（STATE 仍为未鉴权）。
  /// 因此在未绑定卡上 BIND 成功后，必须用同一 PIN/称呼和 BIND 返回的槽位立刻补发
  /// 一次 AUTH(0x02, register_new=0, known_slot=slot)，AUTH 成功后才保存注册标记。
  Future<bool> authenticate(String pin, {String? name}) async {
    final transport = _transport;
    if (transport == null) {
      _lastError = '请先连接卡片';
      notifyListeners();
      return false;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final current = _state ?? await transport.readState();
      final displayName = name ?? _prefs.parentName ?? '家长';
      final deviceId = _activeDevice?.id ?? (transport.isMock ? 'mock' : '');
      final pendingBindSlot =
          deviceId.isEmpty ? null : _pendingBindSlots[deviceId];
      final needsRegister =
          deviceId.isNotEmpty && !_prefs.isCardRegistered(deviceId);

      int slot;
      int role;
      if (!current.isBound) {
        final bindResponse = await transport.control(
          ControlOp.bind,
          (ByteWriter()
                ..u32(pinHash(pin))
                ..fixedString(displayName, 6))
              .toBytes(),
        );
        if (!bindResponse.isOk) {
          _lastError = bindResponse.statusLabel;
          await _refreshStateQuietly(transport);
          return false;
        }
        final bindReader = bindResponse.reader;
        final bindSlot = bindReader.u8();
        final bindRole = bindReader.u8();
        if (deviceId.isNotEmpty) {
          _pendingBindSlots[deviceId] = bindSlot;
        }
        final authResponse = await transport.control(
          ControlOp.auth,
          (ByteWriter()
                ..u32(pinHash(pin))
                ..fixedString(displayName, 6)
                ..u8(0)
                ..u8(bindSlot))
              .toBytes(),
        );
        if (!authResponse.isOk) {
          _lastError = authResponse.statusLabel;
          await _refreshStateQuietly(transport);
          return false;
        }
        final authReader = authResponse.reader;
        slot = authReader.u8();
        role = authReader.u8();
        if (slot == 0) {
          // 理论上不会发生；保底使用 BIND 返回的槽位避免写入无效家长槽。
          slot = bindSlot;
          if (role == 0) role = bindRole;
        }
      } else {
        final registerNew = pendingBindSlot == null && needsRegister;
        final knownSlot = pendingBindSlot ??
            (deviceId.isEmpty ? 0 : _prefs.cardSlot(deviceId));
        final authResponse = await transport.control(
          ControlOp.auth,
          (ByteWriter()
                ..u32(pinHash(pin))
                ..fixedString(displayName, 6)
                ..u8(registerNew ? 1 : 0)
                ..u8(knownSlot))
              .toBytes(),
        );
        if (!authResponse.isOk) {
          _lastError = authResponse.statusLabel;
          await _refreshStateQuietly(transport);
          return false;
        }
        final authReader = authResponse.reader;
        slot = authReader.u8();
        role = authReader.u8();
      }

      _parent = ParentSlot(slot: slot, role: role, name: displayName);
      _parentNames[slot] = displayName;
      await _prefs.saveParent(pin: pin, name: displayName);
      if (deviceId.isNotEmpty) {
        await _prefs.markCardRegistered(deviceId);
        await _prefs.setCardSlot(deviceId, slot);
        _pendingBindSlots.remove(deviceId);
      }
      _state = await transport.readState();
      return true;
    } on CardException catch (error) {
      _lastError = error.message;
      // BIND 可能已成功而 AUTH 才抛异常：尽力刷新本地 STATE，避免长期停在
      // 旧 unbound，导致重试再次发 BIND 而不是直接 AUTH；刷新失败不覆盖原始错误。
      await _refreshStateQuietly(transport);
      return false;
    } on Object catch (error) {
      _lastError = '鉴权失败：$error';
      await _refreshStateQuietly(transport);
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// 忘记密码兜底：在卡片 30 秒重置窗口内发送 RESET_BIND(0x06)。
  /// 只清空家长绑定与密码，卡片上的积分、流水与宠物成长均保留。
  Future<bool> resetBind() async {
    final transport = _transport;
    if (transport == null) {
      _lastError = '请先连接卡片';
      notifyListeners();
      return false;
    }
    try {
      final response =
          await transport.control(ControlOp.resetBind, const <int>[]);
      if (!response.isOk) {
        _lastError = response.statusLabel;
        notifyListeners();
        return false;
      }
      final deviceId = _activeDevice?.id ?? (transport.isMock ? 'mock' : '');
      if (deviceId.isNotEmpty) await _prefs.clearCardRegistration(deviceId);
      _parent = null;
      _parentNames.clear();
      _pendingBindSlots.clear();
      _history = const <TxRecord>[];
      _lastSyncedIndex = 0;
      _state = await transport.readState();
      return true;
    } on CardException catch (error) {
      _lastError = error.message;
      return false;
    } on Object catch (error) {
      _lastError = '重置失败：$error';
      return false;
    } finally {
      notifyListeners();
    }
  }

  /// 读取状态 + 按需增量同步流水 / 宠物仓库。
  ///
  /// 默认全量同步（[includeHistory]=true、[includePets]=true），供初始化与手动刷新用；
  /// 具体写操作只同步受影响的维度，避免每次加减分/喂养/切槽都触发 32 槽宠物仓库遍历。
  Future<void> refresh({
    bool includeHistory = true,
    bool includePets = true,
  }) async {
    final transport = _transport;
    if (transport == null) return;
    try {
      _state = await transport.readState();
      if (_state?.isAuthenticated ?? false) {
        if (includeHistory) {
          final incoming = await transport.syncHistory(_lastSyncedIndex);
          _history = mergeHistories(_history, incoming);
          final nextIndex = _history.fold<int>(
            0,
            (next, record) => record.index >= next ? record.index + 1 : next,
          );
          final serverCount = _state?.writeCount ?? 0;
          _lastSyncedIndex = nextIndex > serverCount ? nextIndex : serverCount;
        }
        if (includePets) {
          _pets = await transport.listPets();
        }
        _ingestParentNames();
      }
    } on CardException catch (error) {
      _lastError = error.message;
    } on Object catch (error) {
      _lastError = '读取卡片数据失败';
      debugPrint('refresh failed: $error');
    }
    notifyListeners();
  }

  // ------------------------------------------------------------- 积分

  Future<bool> addPoints(Reason reason, int delta) async {
    final transport = _transport;
    if (transport == null || !isAuthenticated) {
      _lastError = '请先解锁家长密码';
      notifyListeners();
      return false;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final payload = (ByteWriter()
            ..u16(_nextClientSeq())
            ..i16(delta)
            ..u8(reason.id)
            ..u32(_nowSeconds()))
          .toBytes();
      final response = await transport.control(ControlOp.add, payload);
      if (!response.isOk) {
        _lastError = response.statusLabel;
        return false;
      }
      final reader = response.reader;
      final points = reader.i32();
      final writeCount = reader.u32();
      _state = _state?.copyWith(totalPoints: points, writeCount: writeCount) ??
          CardState(totalPoints: points, writeCount: writeCount);
      await refresh(includePets: false);
      return true;
    } on CardException catch (error) {
      _lastError = error.message;
      return false;
    } on Object catch (error) {
      _lastError = '加分失败：$error';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<FeedOutcome?> feed() async {
    final transport = _transport;
    if (transport == null || !isAuthenticated) {
      _lastError = '请先解锁家长密码';
      notifyListeners();
      return null;
    }
    final beforeStage = _state?.petStage ?? PetStage.egg;
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final response = await transport.control(
        ControlOp.feed,
        (ByteWriter()..u32(_nowSeconds())).toBytes(),
      );
      if (!response.isOk) {
        _lastError = response.statusLabel;
        return null;
      }
      final reader = response.reader;
      final points = reader.i32();
      final stage = reader.u8();
      final xp = reader.u16();
      _state = (_state ?? const CardState()).copyWith(
        totalPoints: points,
        petStage: stage,
        growthXp: xp,
      );
      await refresh(includePets: false);
      return FeedOutcome(
        evolved: stage > beforeStage,
        stage: stage,
        growthXp: xp,
        cost: PetStage.feedCost(beforeStage),
      );
    } on CardException catch (error) {
      _lastError = error.message;
      return null;
    } on Object catch (error) {
      _lastError = '喂养失败：$error';
      return null;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  // ------------------------------------------------------------- 宠物仓库

  Future<bool> writeBuiltInPet(BuiltInPet pet) async {
    final transport = _transport;
    if (transport == null || !isAuthenticated) {
      _lastError = '请先解锁家长密码';
      notifyListeners();
      return false;
    }
    _busy = true;
    _uploadProgress = 0;
    _lastError = null;
    notifyListeners();
    try {
      final bytes = await pet.load();
      await transport.uploadPet(
        bytes,
        onProgress: (progress) {
          _uploadProgress = progress;
          notifyListeners();
        },
      );
      await refresh(includeHistory: false);
      return true;
    } on CardException catch (error) {
      _lastError = error.message;
      return false;
    } on Object catch (error) {
      _lastError = '写入失败：$error';
      return false;
    } finally {
      _busy = false;
      _uploadProgress = null;
      notifyListeners();
    }
  }

  /// 导入家长之间互发的 `.pet` 包：先做 `APET` 头 / 长度 / CRC32 / 结构校验，
  /// 通过后经 PET_BEGIN → PET_XFER → PET_COMMIT 写入卡片。
  ///
  /// 演示模式下 [MockCard] 同样实现 [CardTransport.uploadPet]，因此能完整走通。
  /// 返回写成功的预览信息，失败时置 [lastError] 并返回 `null`。
  Future<PetImportPreview?> importPet(Uint8List bytes) async {
    final transport = _transport;
    if (transport == null) {
      _lastError = '请先连接卡片';
      notifyListeners();
      return null;
    }
    if (!isAuthenticated) {
      _lastError = '请先解锁家长密码';
      notifyListeners();
      return null;
    }
    final PetImportPreview preview;
    try {
      preview = inspectPetBytes(bytes);
    } on PetImportException catch (error) {
      _lastError = error.message;
      notifyListeners();
      return null;
    }
    _busy = true;
    _uploadProgress = 0;
    _lastError = null;
    notifyListeners();
    try {
      await transport.uploadPet(
        bytes,
        onProgress: (progress) {
          _uploadProgress = progress;
          notifyListeners();
        },
      );
      await refresh(includeHistory: false);
      return preview;
    } on CardException catch (error) {
      _lastError = error.message;
      return null;
    } on Object catch (error) {
      _lastError = '导入失败：$error';
      return null;
    } finally {
      _busy = false;
      _uploadProgress = null;
      notifyListeners();
    }
  }

  Future<bool> deletePet(int petId) async {
    final transport = _transport;
    if (transport == null) return false;
    if (!isAuthenticated) {
      _lastError = '请先解锁家长密码';
      notifyListeners();
      return false;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      await transport.deletePet(petId);
      await refresh(includeHistory: false);
      return true;
    } on CardException catch (error) {
      _lastError = error.message;
      return false;
    } on Object catch (error) {
      _lastError = '删除失败：$error';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// 旧版出战命令（0x07 SET_PET）：新客户端请改用卡上宠物书的
  /// [setActivePetSlot]（0x16）/ [setPetBookSlot]（0x17）。
  ///
  /// 保留仅为兼容旧客户端，公开 API 不删除。
  @Deprecated('Use setActivePetSlot / setPetBookSlot instead')
  Future<bool> activatePet(int petId) async {
    final transport = _transport;
    if (transport == null || !isAuthenticated) {
      _lastError = '请先解锁家长密码';
      notifyListeners();
      return false;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final response = await transport.control(
        ControlOp.setPet,
        (ByteWriter()..u16(petId)).toBytes(),
      );
      if (!response.isOk) {
        _lastError = response.statusLabel;
        return false;
      }
      await refresh(includeHistory: false, includePets: false);
      return true;
    } on CardException catch (error) {
      _lastError = error.message;
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  // ------------------------------------------------------------- 卡上宠物书

  /// 读取卡上第 [slot] 个固定槽位（0x15 PET_BOOK_GET）。
  ///
  /// 失败时返回 `null` 并写入 [lastError]；空槽也会返回 [PetBookSlot.used]=false
  /// 的对象，只有通信／协议错误才返回 `null`。
  Future<PetBookSlot?> fetchPetBookSlot(int slot) async {
    final transport = _transport;
    if (transport == null) {
      _lastError = '请先连接卡片';
      notifyListeners();
      return null;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final response = await transport.control(
        ControlOp.petBookGet,
        <int>[slot & 0xFF],
      );
      if (!response.isOk) {
        _lastError = response.statusLabel;
        return null;
      }
      return PetBookSlot.fromBytes(response.data);
    } on CardException catch (error) {
      _lastError = error.message;
      return null;
    } on Object catch (error) {
      _lastError = '读取宠物槽位失败：$error';
      return null;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// 把卡上第 [slot] 只设为出战（0x16 PET_BOOK_SET_ACTIVE）。
  Future<bool> setActivePetSlot(int slot) async {
    final transport = _transport;
    if (transport == null || !isAuthenticated) {
      _lastError = '请先解锁家长密码';
      notifyListeners();
      return false;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final response = await transport.control(
        ControlOp.petBookSetActive,
        <int>[slot & 0xFF],
      );
      if (!response.isOk) {
        _lastError = response.statusLabel;
        return false;
      }
      await refresh(includeHistory: false, includePets: false);
      return true;
    } on CardException catch (error) {
      _lastError = error.message;
      return false;
    } on Object catch (error) {
      _lastError = '切换出战宠物失败：$error';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// 当前卡上书册里是否已有同 [petId] 占用其他槽位（用于区分 0x17 状态 7 的提示文案）。
  Future<bool> _hasPetInOtherBookSlot(
    CardTransport transport,
    int slot,
    int petId,
  ) async {
    if (slot < 0 || slot >= kCardPetSlotCount || petId <= 0) return false;
    for (var i = 0; i < kCardPetSlotCount; i++) {
      if (i == slot) continue;
      try {
        final response =
            await transport.control(ControlOp.petBookGet, <int>[i]);
        if (!response.isOk) continue;
        final info = PetBookSlot.fromBytes(response.data);
        if (info.used && info.petId == petId) return true;
      } on Object {
        // 读不到书册时无法确认是重复占用，退回通用提示。
        continue;
      }
    }
    return false;
  }

  /// 把仓库宠物 [petId] 写入卡上第 [slot] 个固定槽位（0x17 PET_BOOK_SET_SLOT）。
  ///
  /// 会覆盖该槽原有宠物及其成长进度，调用方需先让家长确认。
  Future<bool> setPetBookSlot(int slot, int petId) async {
    final transport = _transport;
    if (transport == null || !isAuthenticated) {
      _lastError = '请先解锁家长密码';
      notifyListeners();
      return false;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final response = await transport.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(slot)
              ..u16(petId))
            .toBytes(),
      );
      if (!response.isOk) {
        // 0x17 对"同一宠物已在其他卡槽"与"槽位/宠物资源非法"统一回状态 7，
        // 先查当前书册确认是否真的重复占用，只有确实重复时才显示占用文案。
        if (response.status == CardStatus.notAllowed) {
          final duplicate = await _hasPetInOtherBookSlot(transport, slot, petId);
          _lastError = duplicate
              ? '这只宠物已在其他卡槽中，可先清空原槽再放入'
              : '卡片拒绝了该操作，请刷新卡槽后重试（状态 7）';
        } else {
          _lastError = response.statusLabel;
        }
        return false;
      }
      await refresh(includeHistory: false, includePets: false);
      return true;
    } on CardException catch (error) {
      _lastError = error.message;
      return false;
    } on Object catch (error) {
      _lastError = '写入卡上槽位失败：$error';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// 读取卡片标题（0x19 TITLE_GET）。
  ///
  /// 成功但卡片未设置标题时返回空字符串（界面回退默认「我的积分卡」）；
  /// 通信失败返回 `null` 并写入 [lastError]。
  Future<String?> fetchTitle() async {
    final transport = _transport;
    if (transport == null) {
      _lastError = '请先连接卡片';
      notifyListeners();
      return null;
    }
    try {
      final response =
          await transport.control(ControlOp.titleGet, const <int>[]);
      if (!response.isOk) {
        _lastError = response.statusLabel;
        notifyListeners();
        return null;
      }
      _title = CardTitle.decode(response.data);
      notifyListeners();
      return _title;
    } on CardException catch (error) {
      _lastError = error.message;
      notifyListeners();
      return null;
    } on Object catch (error) {
      _lastError = '读取卡片标题失败：$error';
      notifyListeners();
      return null;
    }
  }

  /// 写入卡片标题（0x18 TITLE_SET）；[title] 最多 8 个字符，编码为 26 字节。
  /// 传空字符串表示清除自定义标题，卡片恢复默认文案。
  Future<bool> setTitle(String title) async {
    final transport = _transport;
    if (transport == null || !isAuthenticated) {
      _lastError = '请先解锁家长密码';
      notifyListeners();
      return false;
    }
    final invalid = CardTitle.validate(title);
    if (invalid != null) {
      _lastError = invalid;
      notifyListeners();
      return false;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final response = await transport.control(
        ControlOp.titleSet,
        CardTitle.encode(title),
      );
      if (!response.isOk) {
        _lastError = response.statusLabel;
        return false;
      }
      // 回读卡端实际存的值：卡端会按「8 字符 / 24 B」截断，避免 UI 仍显示原串。
      final actual = await transport.control(ControlOp.titleGet, const <int>[]);
      _title = actual.isOk ? CardTitle.decode(actual.data) : title;
      return true;
    } on CardException catch (error) {
      _lastError = error.message;
      return false;
    } on Object catch (error) {
      _lastError = '保存标题失败：$error';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  // ------------------------------------------------------------- 备份与恢复

  /// 卡片编号：`AIPASS-XXXX`（演示模式为 `AIPASS-DEMO`）。
  String get cardId {
    final device = _activeDevice;
    if (device != null) {
      final suffix = device.suffix;
      if (suffix.isNotEmpty) return 'AIPASS-$suffix';
    }
    return _isDemo ? 'AIPASS-DEMO' : 'AIPASS-0000';
  }

  /// 当前卡片的 BLE 地址（Android 为 MAC，如 `AA:BB:CC:DD:EE:FF`）。
  /// 演示模式或未连接时为空串。
  String get bleMac {
    if (_isDemo) return '';
    return normalizeMac(_activeDevice?.id ?? '');
  }

  /// 当前卡片的广播名（`AIPASS-3F2A`），跨平台稳定的卡片标识。
  ///
  /// 优先用扫到的设备名；部分 Android 首包没有名字，此时按固件
  /// `build_name()` 的规则用 MAC 后两字节推导。未连接或演示模式为空串。
  String get cardName {
    if (_isDemo) return '';
    final device = _activeDevice;
    if (device == null) return '';
    final named = normalizeCardName(device.name);
    if (named.isNotEmpty) return named;
    return advertisedNameForMac(device.id);
  }

  /// 把恢复出来的数据先落到内存态（不写卡片），让界面立即显示备份内容。
  void adoptRestoredState({
    required CardState state,
    required List<TxRecord> history,
  }) {
    final bindState = _state?.bindState ?? BindState.unauthenticated;
    _state = state.copyWith(bindState: bindState);
    final sorted = List<TxRecord>.from(history)
      ..sort((a, b) => a.index.compareTo(b.index));
    _history = sorted;
    final nextIndex = sorted.fold<int>(
      0,
      (next, record) => record.index >= next ? record.index + 1 : next,
    );
    _lastSyncedIndex =
        nextIndex > state.writeCount ? nextIndex : state.writeCount;
    notifyListeners();
  }

  /// 走 0x08/0x09/0x0A 把整卡数据写回卡片。
  ///
  /// 卡片未处于「未绑定」或 30 秒重置窗口时，卡片会返回未鉴权，这里换成可读提示。
  Future<bool> writeBackToCard({
    required CardState state,
    required List<TxRecord> history,
  }) async {
    final transport = _transport;
    if (transport == null) {
      _lastError = '请先连接卡片';
      notifyListeners();
      return false;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final records = List<TxRecord>.from(history)
        ..sort((a, b) => a.index.compareTo(b.index));
      final feedCount =
          records.where((record) => record.reasonId == Reason.feed).length;
      // 蛋阶段每次喂养 +5 温暖，10 次到 50 封顶；已破壳则固定记满。
      final eggGoal = PetStage.stageGoal(PetStage.egg);
      final warmth = state.petStage >= PetStage.baby
          ? eggGoal
          : math.min(eggGoal, feedCount * PetStage.feedXp(PetStage.egg));
      await transport.restoreToCard(
        totalPoints: state.totalPoints,
        totalEarned: state.totalEarned,
        writeCount: state.writeCount,
        activePetId: state.activePetId,
        petElement: state.petElement,
        petStage: state.petStage,
        warmth: warmth,
        growthXp: state.growthXp,
        feedCount: feedCount,
        records: records,
      );
      await refresh(includePets: false);
      return true;
    } on CardException catch (error) {
      _lastError = _restoreErrorLabel(error);
      return false;
    } on Object catch (error) {
      _lastError = '写回卡片失败：$error';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  String _restoreErrorLabel(CardException error) {
    switch (error.status) {
      case CardStatus.unauthenticated:
        return '卡片没打开恢复窗口：请在卡片上长按上键 5 秒，看到重置提示后再试';
      case CardStatus.notAllowed:
        return '卡片当前不允许整卡恢复：需卡片未绑定，或处于 30 秒重置窗口内';
      case CardStatus.noSpace:
        return '卡片空间不足，无法写入整卡数据';
      case CardStatus.crcError:
        return '卡片校验失败，请重试一次';
      default:
        return error.message;
    }
  }

  String? get savedPin => _prefs.pin;

  String? get savedParentName => _prefs.parentName;

  bool get hasPin => _prefs.hasPin;

  bool get nfcWritten => _prefs.nfcWritten;

  Future<void> markNfcWritten() => _prefs.markNfcWritten();

  void clearError() {
    if (_lastError == null) return;
    _lastError = null;
    notifyListeners();
  }

  // ------------------------------------------------------------- 内部

  void _ingestParentNames() {
    final transport = _transport;
    if (transport is MockCard) {
      _parentNames
        ..clear()
        ..addAll(transport.parentNames);
    }
    final mine = _parent;
    if (mine != null) _parentNames[mine.slot] = mine.name;
  }

  int _nextClientSeq() {
    if (_clientSeq == 0) {
      _clientSeq = DateTime.now().millisecondsSinceEpoch % 60000;
    }
    _clientSeq = (_clientSeq + 1) & 0xFFFF;
    return _clientSeq;
  }

  int _nowSeconds() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  void dispose() {
    _disposed = true;
    unawaited(disconnect());
    super.dispose();
  }
}

/// 本周起点（周一 00:00）。
DateTime weekStart(DateTime now) {
  final day = DateTime(now.year, now.month, now.day);
  return day.subtract(Duration(days: now.weekday - 1));
}
