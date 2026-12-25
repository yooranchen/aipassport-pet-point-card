import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/bytes.dart';
import '../core/card_title.dart';
import '../core/crc32.dart';
import '../core/protocol.dart';
import '../models/card_state.dart';
import '../models/pet_package.dart';
import '../models/pet_slot.dart';
import '../models/tx_record.dart';
import 'card_transport.dart';

/// 内存版积分卡模拟器。
///
/// 完整模拟契约 §3/§5 的行为：480 条流水环形档案、8 个家长槽位、
/// 密码 5 次错误锁定 60 秒、`client_seq` 幂等、喂养进化、32 槽宠物仓库、
/// `.pet` 上传与 payload CRC 校验（与固件 PET_COMMIT 一致），以及 RESET_BIND 的 30 秒窗口。
class MockCard implements CardTransport {
  MockCard({
    this.deviceName = '小宝的积分卡',
    this.cardSuffix = '3F2A',
    Duration latency = const Duration(milliseconds: 150),
    DateTime Function()? clock,
    bool seed = true,
  })  : _latency = latency,
        _clock = clock ?? DateTime.now {
    if (seed) _seedDemo();
  }

  @override
  final String deviceName;
  final String cardSuffix;
  final Duration _latency;
  final DateTime Function() _clock;

  final StreamController<CardState> _stateController =
      StreamController<CardState>.broadcast();
  final StreamController<void> _disconnectController =
      StreamController<void>.broadcast();

  int _totalPoints = 0;
  int _totalEarned = 0;
  int _writeCount = 0;
  int _bindState = BindState.unbound;
  int _activePetId = 0;
  int _petElement = PetElement.none;
  int _petStage = PetStage.egg;
  int _growthXp = 0;

  /// 卡上固定 4 槽宠物书与当前出战槽。
  final List<_BookPet> _book =
      List<_BookPet>.generate(kCardPetSlotCount, (_) => _BookPet.empty());
  int _activeBookSlot = 0;

  /// 卡片自定义标题（空串表示用固件默认文案）。
  String _title = '';

  int? _authSlot;
  final Map<int, String> _parentNames = <int, String>{};
  final Map<int, int> _parentPins = <int, int>{};
  int _failedPinAttempts = 0;
  DateTime? _lockUntil;

  final List<TxRecord> _ledger = <TxRecord>[];
  final Set<String> _processedSeq = <String>{};
  final List<_MockPet> _petSlots =
      List<_MockPet>.generate(kPetSlotCount, (i) => _MockPet(i));
  _PendingUpload? _pendingUpload;
  DateTime? _resetWindowUntil;
  bool _disposed = false;

  @override
  bool get isMock => true;

  @override
  bool get isConnected => !_disposed;

  @override
  CardState? get state => currentState;

  @override
  Stream<CardState> get stateStream => _stateController.stream;

  @override
  Stream<void> get disconnectStream => _disconnectController.stream;

  /// 当前卡片状态快照。
  CardState get currentState => CardState(
        bindState: _bindState,
        totalPoints: _totalPoints,
        totalEarned: _totalEarned,
        writeCount: _writeCount,
        activePetId: _activePetId,
        petElement: _petElement,
        petStage: _petStage,
        growthXp: _growthXp,
      );

  /// 演示模式展示用的固定密码。
  static const String demoPin = '1234';

  /// 已登记的家长（槽位 → 名字）。
  Map<int, String> get parentNames =>
      Map<int, String>.unmodifiable(_parentNames);

  List<TxRecord> get ledger => List<TxRecord>.unmodifiable(_ledger);

  /// 32 槽宠物仓库快照。
  List<PetSlotInfo> get petSlotInfos => _petSlots
      .map((pet) => PetSlotInfo(
            slot: pet.slot,
            used: pet.valid,
            petId: pet.petId,
            name: pet.name,
            crc32: pet.crc32,
          ))
      .toList();

  /// 卡上 4 槽宠物书快照。
  List<PetBookSlot> get bookSlotInfos => <PetBookSlot>[
        for (var i = 0; i < _book.length; i++)
          PetBookSlot(
            slot: i,
            used: _book[i].used,
            active: _book[i].used && i == _activeBookSlot,
            petId: _book[i].petId,
            stage: _book[i].stage,
            warmth: _book[i].warmth,
            growthXp: _book[i].growthXp,
          ),
      ];

  /// 当前卡片标题（可能为空串）。
  String get cardTitle => _title;

  @override
  Future<void> connect() async {
    await _delay();
    _bindState = _bindState == BindState.unbound
        ? BindState.unbound
        : BindState.unauthenticated;
    _authSlot = null;
    _notifyState();
  }

  @override
  Future<void> startNotifications() async {
    await _delay(short: true);
  }

  @override
  Future<CardState> readState() async {
    await _delay(short: true);
    return currentState;
  }

  @override
  Future<CardResponse> control(int op, List<int> payload) async {
    await _delay();
    if (_disposed) {
      throw const CardException(-1, '卡片已断开');
    }
    final reader = ByteReader(payload);
    switch (op) {
      case ControlOp.bind:
        return _onBind(reader);
      case ControlOp.auth:
        return _onAuth(reader);
      case ControlOp.add:
        return _onAdd(reader);
      case ControlOp.syncReq:
        return _onSyncReq(reader);
      case ControlOp.feed:
        return _onFeed(reader);
      case ControlOp.resetBind:
        return _onResetBind();
      case ControlOp.setPet:
        return _onSetPet(reader);
      case ControlOp.petList:
        return _ok(op, <int>[PetSlotInfo.terminator, kPetSlotCount]);
      case ControlOp.petBegin:
        return _onPetBegin(reader);
      case ControlOp.petCommit:
        return _onPetCommit(reader);
      case ControlOp.petDelete:
        return _onPetDelete(reader);
      case ControlOp.petBookGet:
        return _onPetBookGet(reader);
      case ControlOp.petBookSetActive:
        return _onPetBookSetActive(reader);
      case ControlOp.petBookSetSlot:
        return _onPetBookSetSlot(reader);
      case ControlOp.titleSet:
        return _onTitleSet(payload);
      case ControlOp.titleGet:
        return _onTitleGet();
      default:
        return _response(op, CardStatus.notAllowed);
    }
  }

  @override
  Future<List<TxRecord>> syncHistory(int sinceCount) async {
    await _delay();
    // 历史读取是登录前可用的只读通道(与固件一致,不要求鉴权)。
    if (sinceCount <= 0) return List<TxRecord>.from(_ledger);
    return _ledger.where((record) => record.index >= sinceCount).toList();
  }

  @override
  Future<List<PetSlotInfo>> listPets() async {
    await _delay(short: true);
    return petSlotInfos;
  }

  @override
  Future<PetUploadResult> uploadPet(
    Uint8List package, {
    void Function(double progress)? onProgress,
  }) async {
    final parsed = PetPackage.parse(package);
    final beginPayload = (ByteWriter()
          ..u16(parsed.petId)
          ..u32(package.length)
          ..u32(PetPackage.payloadCrc32(package)))
        .toBytes();
    final begin = await control(ControlOp.petBegin, beginPayload);
    if (!begin.isOk) throw CardException.fromResponse(begin);
    final slot = begin.data.isEmpty ? 0 : begin.data[0];

    const chunkSize = 200;
    for (var offset = 0; offset < package.length; offset += chunkSize) {
      final end = math.min(offset + chunkSize, package.length);
      _writePetChunk(offset, package.sublist(offset, end));
      onProgress?.call(end / package.length);
      if (_latency > Duration.zero) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    final commit = await control(
      ControlOp.petCommit,
      (ByteWriter()..u16(parsed.petId)).toBytes(),
    );
    if (!commit.isOk) throw CardException.fromResponse(commit);
    return PetUploadResult(
      petId: parsed.petId,
      slot: slot,
      bytesWritten: package.length,
    );
  }

  @override
  Future<void> deletePet(int petId) async {
    final response = await control(
      ControlOp.petDelete,
      (ByteWriter()..u16(petId)).toBytes(),
    );
    if (!response.isOk) throw CardException.fromResponse(response);
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _authSlot = null;
    if (!_stateController.isClosed) await _stateController.close();
    if (!_disconnectController.isClosed) await _disconnectController.close();
  }

  /// 模拟蓝牙断开（演示模式手动触发）。
  void simulateDisconnect() {
    _authSlot = null;
    if (!_disconnectController.isClosed) _disconnectController.add(null);
  }

  @override
  Future<void> restoreToCard({
    required int totalPoints,
    required int totalEarned,
    required int writeCount,
    required int activePetId,
    required int petElement,
    required int petStage,
    required int warmth,
    required int growthXp,
    required int feedCount,
    required List<TxRecord> records,
  }) async {
    await _delay();
    final now = _clock();
    final inWindow =
        _resetWindowUntil != null && now.isBefore(_resetWindowUntil!);
    if (_bindState != BindState.unbound && !inWindow) {
      throw const CardException(CardStatus.unauthenticated, '未鉴权');
    }
    if (records.length > kHistoryCapacity ||
        writeCount < records.length ||
        petStage < 0 ||
        petStage > 3) {
      throw const CardException(CardStatus.notAllowed, '状态不允许');
    }
    final sorted = List<TxRecord>.from(records)
      ..sort((a, b) => a.index.compareTo(b.index));
    _totalPoints = totalPoints;
    _totalEarned = totalEarned;
    _writeCount = writeCount;
    _activePetId = activePetId;
    _petElement = petElement;
    _petStage = petStage;
    _growthXp = growthXp;
    _ledger.clear();
    for (var i = 0; i < sorted.length; i++) {
      final r = sorted[i];
      _ledger.add(TxRecord(
        index: i,
        timestamp: r.timestamp,
        delta: r.delta,
        reasonId: r.reasonId,
        meta: r.meta,
      ));
    }
    _processedSeq.clear();
    _notifyState();
  }

  /// 打开 RESET_BIND 窗口（模拟长按上键 5 秒）。
  void openResetWindow({Duration window = const Duration(seconds: 30)}) {
    _resetWindowUntil = _clock().add(window);
  }

  // ---------------------------------------------------------------- CONTROL

  CardResponse _onBind(ByteReader reader) {
    final hash = reader.u32();
    final name = reader.fixedString(6);

    // 对齐固件 points_model_bind()：
    // - 同一 PIN 再次 BIND：只更新原槽位称呼，返回原 slot/role，不建立鉴权；
    // - 新 PIN：按空槽顺序分配，首个家长 role=1(admin)、其余 0(member)；
    // - 家长槽已满：回 NO_SPACE。
    // BIND 只创建/更新家长槽位，鉴权态只能由 AUTH 建立。
    int? slot = _findParentSlotByPin(hash);
    if (slot != null) {
      if (name.isNotEmpty) _parentNames[slot] = name;
    } else {
      slot = _allocateParentSlot();
      if (slot == null) {
        return _response(ControlOp.bind, CardStatus.noSpace);
      }
      _parentPins[slot] = hash;
      _parentNames[slot] = name.isEmpty ? '管理员' : name;
    }
    // 对齐固件 points_model_bind():BIND 不改 runtime.auth_slot,已鉴权连接上
    // BIND 新家长不会掉会话;只有原本无鉴权会话(含未绑定首次 BIND)时保持未鉴权。
    if (_authSlot == null) {
      _bindState = BindState.unauthenticated;
    }
    _notifyState();
    return _ok(ControlOp.bind, <int>[slot, _parentRole(slot)]);
  }

  CardResponse _onAuth(ByteReader reader) {
    final now = _clock();
    final lockUntil = _lockUntil;
    if (lockUntil != null && now.isBefore(lockUntil)) {
      return _response(ControlOp.auth, CardStatus.locked);
    }
    final hash = reader.u32();
    final name = reader.fixedString(6);
    // 对齐固件 points_ble.c 的解析：remaining>=1 即读取 register flags，
    // remaining>=2 再读 known_slot；11 字节旧形态(只有 flags)不能因缺
    // known_slot 把 flags 一起忽略。
    final hasFlags = reader.remaining >= 1;
    final registerNew = hasFlags && (reader.u8() & 0x01) != 0;
    final knownSlot = reader.remaining >= 1 ? reader.u8() : 0;

    // 对齐固件 points_model_auth_ex():未绑定卡没有可匹配家长槽，同样按 PIN
    // 错误累计失败次数，第 5 次进入锁定（不是笼统的 notAllowed）。
    if (!_parentPins.containsValue(hash)) {
      _failedPinAttempts++;
      if (_failedPinAttempts >= 5) {
        _lockUntil = now.add(const Duration(seconds: 60));
        _failedPinAttempts = 0;
        _notifyState();
        return _response(ControlOp.auth, CardStatus.locked);
      }
      return _response(ControlOp.auth, CardStatus.wrongPin);
    }

    int? slot;
    if (registerNew) {
      slot = _allocateParentSlot();
      if (slot == null) {
        // 固件在 register_new 无空槽直接回 NO_SPACE，不会提前清零 PIN 失败
        // 计数/锁定状态。
        return _response(ControlOp.auth, CardStatus.noSpace);
      }
      _failedPinAttempts = 0;
      _lockUntil = null;
      _parentPins[slot] = hash;
      _parentNames[slot] = name.isEmpty ? '家长$slot' : name;
    } else {
      // 带 known_slot 且命中同 PIN 原槽时用该槽；否则(含 10 字节旧形态，
      // 无 flags/known_slot)按 PIN 匹配原槽并改名，绝不按 name 另分配新槽。
      if (knownSlot >= 1 &&
          knownSlot <= kParentSlotCount &&
          _parentPins[knownSlot] == hash) {
        slot = knownSlot;
      } else {
        slot = _findParentSlotByPin(hash) ?? 1;
      }
      _failedPinAttempts = 0;
      _lockUntil = null;
      if (name.isNotEmpty) _parentNames[slot] = name;
    }
    _bindState = BindState.authenticated;
    _authSlot = slot;
    _notifyState();
    return _ok(ControlOp.auth, <int>[slot, _parentRole(slot)]);
  }

  CardResponse _onAdd(ByteReader reader) {
    if (_authSlot == null || _bindState != BindState.authenticated) {
      return _response(ControlOp.add, CardStatus.unauthenticated);
    }
    final seq = reader.u16();
    final delta = reader.i16();
    final reason = reader.u8();
    final ts = reader.u32();

    final key = '$_authSlot:$seq';
    if (_processedSeq.contains(key)) {
      return _ok(ControlOp.add, _pointsAndCount());
    }

    if (delta < 0 && _totalPoints + delta < 0) {
      return _response(ControlOp.add, CardStatus.insufficientPoints);
    }

    _processedSeq.add(key);
    _appendTx(delta: delta, reasonId: reason, slot: _authSlot!, ts: ts);
    _notifyState();
    return _ok(ControlOp.add, _pointsAndCount());
  }

  CardResponse _onSyncReq(ByteReader reader) {
    reader.u32(); // since_count，实体由 syncHistory 直接读取
    // 历史读取是登录前可用的只读通道(与固件一致,不要求鉴权)。
    return _ok(
      ControlOp.syncReq,
      (ByteWriter()..u32(_writeCount)).toBytes(),
    );
  }

  CardResponse _onFeed(ByteReader reader) {
    if (_authSlot == null || _bindState != BindState.authenticated) {
      return _response(ControlOp.feed, CardStatus.unauthenticated);
    }
    final ts = reader.u32();
    // 与固件 points_model_feed 一致：没有出战宠物(pet_id==0)返回状态 7，
    // 不得消耗积分或推进成长。清空唯一宠物后 _loadActiveBook 会把镜像归零。
    if (_activePetId == 0) {
      return _response(ControlOp.feed, CardStatus.notAllowed);
    }
    if (_petStage >= PetStage.advanced) {
      return _response(ControlOp.feed, CardStatus.notAllowed);
    }
    final cost = PetStage.feedCost(_petStage);
    if (_totalPoints < cost) {
      return _response(ControlOp.feed, CardStatus.insufficientPoints);
    }
    final xp = PetStage.feedXp(_petStage);
    final goal = PetStage.stageGoal(_petStage);

    _appendTx(
      delta: -cost,
      reasonId: Reason.feed,
      slot: kFeedMetaSlot,
      ts: ts,
    );
    _growthXp += xp;
    if (_growthXp >= goal) {
      _petStage += 1;
      _growthXp = 0;
    }
    _persistActiveBook();
    _notifyState();
    final data = (ByteWriter()
          ..i32(_totalPoints)
          ..u8(_petStage)
          ..u16(_growthXp))
        .toBytes();
    return _ok(ControlOp.feed, data);
  }

  CardResponse _onResetBind() {
    final until = _resetWindowUntil;
    if (until == null || _clock().isAfter(until)) {
      return _response(ControlOp.resetBind, CardStatus.notAllowed);
    }
    _parentNames.clear();
    _parentPins.clear();
    _bindState = BindState.unbound;
    _authSlot = null;
    _resetWindowUntil = null;
    _notifyState();
    return _ok(ControlOp.resetBind, const <int>[]);
  }

  CardResponse _onSetPet(ByteReader reader) {
    if (_authSlot == null) {
      return _response(ControlOp.setPet, CardStatus.unauthenticated);
    }
    final petId = reader.u16();
    final slot = _petSlots.indexWhere((pet) => pet.valid && pet.petId == petId);
    if (slot < 0) {
      return _response(ControlOp.setPet, CardStatus.notAllowed);
    }
    _activePetId = petId;
    _petElement = _petSlots[slot].element;
    _petStage = PetStage.egg;
    _growthXp = 0;
    _notifyState();
    return _ok(ControlOp.setPet, (ByteWriter()..u16(petId)).toBytes());
  }

  CardResponse _onPetBegin(ByteReader reader) {
    if (_authSlot == null) {
      return _response(ControlOp.petBegin, CardStatus.unauthenticated);
    }
    final petId = reader.u16();
    final totalLen = reader.u32();
    final crc = reader.u32();

    if (totalLen < PetPackage.headerLength || totalLen > 1024 * 1024) {
      return _response(ControlOp.petBegin, CardStatus.noSpace);
    }

    var slot = _petSlots.indexWhere((pet) => pet.valid && pet.petId == petId);
    if (slot < 0) slot = _petSlots.indexWhere((pet) => !pet.valid);
    if (slot < 0) {
      return _response(ControlOp.petBegin, CardStatus.noSpace);
    }
    _pendingUpload = _PendingUpload(
      petId: petId,
      totalLength: totalLen,
      crc: crc,
      slot: slot,
      buffer: Uint8List(totalLen),
      received: 0,
    );
    return _ok(ControlOp.petBegin, <int>[slot]);
  }

  CardResponse _onPetCommit(ByteReader reader) {
    final petId = reader.u16();
    final upload = _pendingUpload;
    if (upload == null || upload.petId != petId) {
      return _response(ControlOp.petCommit, CardStatus.crcError);
    }
    if (upload.received != upload.totalLength) {
      return _response(ControlOp.petCommit, CardStatus.crcError);
    }
    // 固件只校验 32 B 文件头之后的 payload CRC；对整包算会导致 COMMIT 必失败。
    if (Crc32.computeRange(
            upload.buffer, PetPackage.headerLength, upload.buffer.length) !=
        upload.crc) {
      return _response(ControlOp.petCommit, CardStatus.crcError);
    }
    late final PetPackage package;
    try {
      package = PetPackage.parse(upload.buffer);
    } on PetFormatException {
      return _response(ControlOp.petCommit, CardStatus.crcError);
    }
    _petSlots[upload.slot] = _MockPet(
      upload.slot,
      petId: petId,
      name: package.name,
      element: package.element,
      crc32: upload.crc,
      valid: true,
    );
    _pendingUpload = null;
    return _ok(ControlOp.petCommit, (ByteWriter()..u16(petId)).toBytes());
  }

  CardResponse _onPetDelete(ByteReader reader) {
    if (_authSlot == null) {
      return _response(ControlOp.petDelete, CardStatus.unauthenticated);
    }
    final petId = reader.u16();
    if (petId == _activePetId) {
      return _response(ControlOp.petDelete, CardStatus.notAllowed);
    }
    final slot = _petSlots.indexWhere((pet) => pet.valid && pet.petId == petId);
    if (slot < 0) {
      return _response(ControlOp.petDelete, CardStatus.notAllowed);
    }
    _petSlots[slot] = _MockPet(slot);
    // 删除资源后清理宠物册：把引用该 pet_id 的非出战槽重置为空槽（出战中的
    // 已在上方被拒绝，不会走到这里）。
    for (var i = 0; i < _book.length; i++) {
      if (i == _activeBookSlot) continue;
      if (_book[i].used && _book[i].petId == petId) {
        _book[i] = _BookPet.empty();
      }
    }
    return _ok(ControlOp.petDelete, (ByteWriter()..u16(petId)).toBytes());
  }

  CardResponse _onPetBookGet(ByteReader reader) {
    final slot = reader.u8();
    if (slot >= kCardPetSlotCount) {
      return _response(ControlOp.petBookGet, CardStatus.notAllowed);
    }
    final pet = _book[slot];
    final data = PetBookSlot(
      slot: slot,
      used: pet.used,
      active: pet.used && slot == _activeBookSlot,
      petId: pet.petId,
      stage: pet.stage,
      warmth: pet.warmth,
      growthXp: pet.growthXp,
    ).toBytes();
    return _ok(ControlOp.petBookGet, data);
  }

  CardResponse _onPetBookSetActive(ByteReader reader) {
    if (_authSlot == null || _bindState != BindState.authenticated) {
      return _response(ControlOp.petBookSetActive, CardStatus.unauthenticated);
    }
    final slot = reader.u8();
    if (slot >= kCardPetSlotCount || !_book[slot].used) {
      return _response(ControlOp.petBookSetActive, CardStatus.notAllowed);
    }
    if (slot != _activeBookSlot) {
      _persistActiveBook();
      _activeBookSlot = slot;
      _loadActiveBook();
      _notifyState();
    }
    return _ok(ControlOp.petBookSetActive, <int>[slot]);
  }

  CardResponse _onPetBookSetSlot(ByteReader reader) {
    if (_authSlot == null || _bindState != BindState.authenticated) {
      return _response(ControlOp.petBookSetSlot, CardStatus.unauthenticated);
    }
    final slot = reader.u8();
    final petId = reader.u16();
    if (slot >= kCardPetSlotCount) {
      return _response(ControlOp.petBookSetSlot, CardStatus.notAllowed);
    }
    // pet_id=0 清空槽位始终允许（不需要仓库里存在该资源）。
    if (petId == 0) {
      _book[slot] = _BookPet.empty();
      if (slot == _activeBookSlot) {
        // 清空的是当前出战槽：顺延到第一个非空的其他槽；没有其他宠物时
        // 保持 active 指向这个已清空的槽（镜像为 0）。
        for (var i = 0; i < _book.length; i++) {
          if (i != slot && _book[i].used) {
            _activeBookSlot = i;
            break;
          }
        }
        _loadActiveBook();
        _notifyState();
      }
      return _ok(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(slot)
              ..u16(0))
            .toBytes(),
      );
    }
    final warehouse =
        _petSlots.indexWhere((pet) => pet.valid && pet.petId == petId);
    if (warehouse < 0) {
      return _response(ControlOp.petBookSetSlot, CardStatus.notAllowed);
    }
    // 同一非 0 pet_id 不可重复占用多个槽（与固件一致）：已存在于另一个槽时
    // 拒绝且不改目标槽；写回当前槽属于幂等重置，允许。
    for (var i = 0; i < _book.length; i++) {
      if (i != slot && _book[i].used && _book[i].petId == petId) {
        return _response(ControlOp.petBookSetSlot, CardStatus.notAllowed);
      }
    }
    // 换槽会覆盖原有成长进度：新宠物一律从蛋开始。
    _book[slot] = _BookPet(
      used: true,
      petId: petId,
      element: _petSlots[warehouse].element,
      stage: PetStage.egg,
      warmth: 0,
      growthXp: 0,
    );
    final hadActive = _activeBookSlot >= 0 &&
        _activeBookSlot < _book.length &&
        _book[_activeBookSlot].used;
    if (slot == _activeBookSlot || !hadActive) {
      // 命中出战槽，或此前已没有有效出战槽(最后一只被清空)：新写入的槽成为出战。
      _activeBookSlot = slot;
      _activePetId = petId;
      _petElement = _petSlots[warehouse].element;
      _petStage = PetStage.egg;
      _growthXp = 0;
      _notifyState();
    }
    return _ok(
      ControlOp.petBookSetSlot,
      (ByteWriter()
            ..u8(slot)
            ..u16(petId))
          .toBytes(),
    );
  }

  CardResponse _onTitleSet(List<int> payload) {
    if (_authSlot == null || _bindState != BindState.authenticated) {
      return _response(ControlOp.titleSet, CardStatus.unauthenticated);
    }
    _title = CardTitle.decode(payload);
    return _ok(ControlOp.titleSet, const <int>[]);
  }

  CardResponse _onTitleGet() {
    return _ok(ControlOp.titleGet, CardTitle.encode(_title));
  }

  // ------------------------------------------------------------------ 内部

  /// 把全局喂养进度写回当前出战的卡上槽位（蛋阶段进度存 warmth）。
  void _persistActiveBook() {
    if (_activeBookSlot >= _book.length) return;
    final pet = _book[_activeBookSlot];
    if (!pet.used) return;
    pet.stage = _petStage;
    pet.warmth = _petStage >= PetStage.baby
        ? PetStage.stageGoal(PetStage.egg)
        : _growthXp;
    pet.growthXp = _petStage == PetStage.egg ? 0 : _growthXp;
  }

  /// 切换出战槽后，把该槽进度载入全局状态（STATE/喂养逻辑仍读这一份）。
  void _loadActiveBook() {
    if (_activeBookSlot >= _book.length) return;
    final pet = _book[_activeBookSlot];
    if (!pet.used) {
      // 出战槽被清空且没有其他宠物可顺延时，镜像归零（与固件一致）。
      _activePetId = 0;
      _petElement = PetElement.none;
      _petStage = PetStage.egg;
      _growthXp = 0;
      return;
    }
    _activePetId = pet.petId;
    _petElement = pet.element;
    _petStage = pet.stage;
    _growthXp = pet.stage == PetStage.egg ? pet.warmth : pet.growthXp;
  }

  void _writePetChunk(int offset, Uint8List data) {
    final upload = _pendingUpload;
    if (upload == null) return;
    final end = math.min(offset + data.length, upload.buffer.length);
    if (offset >= end) return;
    upload.buffer.setRange(offset, end, data.sublist(0, end - offset));
    upload.received = math.max(upload.received, end);
  }

  void _appendTx({
    required int delta,
    required int reasonId,
    required int slot,
    required int ts,
    bool estimated = false,
  }) {
    _writeCount += 1;
    final record = TxRecord(
      index: _writeCount,
      timestamp: ts,
      delta: delta,
      reasonId: reasonId,
      meta: ((slot & 0x0F) << 4) | (estimated ? 0x01 : 0x00),
    );
    _ledger.add(record);
    if (_ledger.length > kHistoryCapacity) {
      _ledger.removeAt(0);
    }
    _totalPoints += delta;
    if (delta > 0) _totalEarned += delta;
  }

  int? _findParentSlotByPin(int hash) {
    for (var slot = 1; slot <= kParentSlotCount; slot++) {
      if (_parentPins[slot] == hash) return slot;
    }
    return null;
  }

  int _parentRole(int slot) {
    if (_parentNames.isEmpty) return ParentRole.member;
    final firstSlot = _parentNames.keys.reduce(math.min);
    return slot == firstSlot ? ParentRole.admin : ParentRole.member;
  }

  int? _allocateParentSlot() {
    for (var slot = 1; slot <= kParentSlotCount; slot++) {
      if (!_parentNames.containsKey(slot)) return slot;
    }
    return null;
  }

  List<int> _pointsAndCount() => (ByteWriter()
        ..i32(_totalPoints)
        ..u32(_writeCount))
      .toBytes();

  CardResponse _ok(int op, List<int> data) => CardResponse(
      op: op, status: CardStatus.ok, data: Uint8List.fromList(data));

  CardResponse _response(int op, int status) =>
      CardResponse(op: op, status: status, data: Uint8List(0));

  void _notifyState() {
    if (_stateController.isClosed) return;
    _stateController.add(currentState);
  }

  Future<void> _delay({bool short = false}) async {
    final duration = short ? Duration.zero : _latency;
    if (duration > Duration.zero) await Future<void>.delayed(duration);
  }

  void _seedDemo() {
    final now = _clock();
    final demoHash = pinHash(demoPin);
    _bindState = BindState.unauthenticated;
    _authSlot = null;
    _parentNames[1] = '妈妈';
    _parentNames[2] = '爸爸';
    _parentNames[3] = '奶奶';
    _parentPins[1] = demoHash;
    _parentPins[2] = demoHash;
    _parentPins[3] = demoHash;
    _activePetId = 101;
    _petElement = PetElement.fire;
    _petStage = PetStage.baby;
    _growthXp = 20;
    _petSlots[0] = _MockPet(0,
        petId: 101, name: '火羽团雀', element: PetElement.fire, valid: true);
    _petSlots[1] = _MockPet(1,
        petId: 102, name: '浪花小鲸', element: PetElement.water, valid: true);
    _petSlots[2] = _MockPet(2,
        petId: 104, name: '苔藓球宝', element: PetElement.leaf, valid: true);

    // 卡上固定 4 槽：101 出战（幼体 20/100），102 孵化中（温暖 20/50），104 未喂养。
    _activeBookSlot = 0;
    _book[0] = _BookPet(
      used: true,
      petId: 101,
      element: PetElement.fire,
      stage: PetStage.baby,
      warmth: 50,
      growthXp: 20,
    );
    _book[1] = _BookPet(
      used: true,
      petId: 102,
      element: PetElement.water,
      stage: PetStage.egg,
      warmth: 20,
      growthXp: 0,
    );
    _book[2] = _BookPet(
      used: true,
      petId: 104,
      element: PetElement.leaf,
      stage: PetStage.egg,
      warmth: 0,
      growthXp: 0,
    );

    // [daysAgo, hour, minute, delta, reasonId, parentSlot]
    const plan = <List<int>>[
      [0, 19, 20, 2, Reason.reading, 1],
      [0, 18, 5, 1, Reason.tidy, 2],
      [1, 21, 0, 2, Reason.sleep, 1],
      [1, 17, 30, -10, Reason.reward, 1],
      [2, 19, 10, 2, Reason.reading, 3],
      [2, 8, 5, 3, Reason.homework, 1],
      [3, 20, 0, 2, Reason.sleep, 2],
      [3, 17, 40, 2, Reason.chores, 3],
      [4, 18, 30, 1, Reason.outdoor, 1],
      [5, 19, 0, 2, Reason.reading, 1],
      [5, 7, 30, 2, Reason.sleep, 2],
      [6, 16, 0, -10, Reason.reward, 3],
      [6, 20, 30, 3, Reason.homework, 1],
      [7, 19, 15, 2, Reason.reading, 2],
      [8, 18, 0, 1, Reason.tidy, 1],
      [9, 20, 10, 2, Reason.sleep, 3],
      [11, 19, 30, 2, Reason.reading, 1],
      [12, 17, 0, 1, Reason.outdoor, 2],
      [14, 19, 0, 3, Reason.homework, 1],
      [16, 20, 0, 2, Reason.sleep, 3],
    ];

    final base = DateTime(now.year, now.month, now.day);
    final entries = <_SeedEntry>[];
    for (var i = 0; i < plan.length; i++) {
      final row = plan[i];
      var time = base
          .subtract(Duration(days: row[0]))
          .add(Duration(hours: row[1], minutes: row[2]));
      if (time.isAfter(now)) {
        time = now.subtract(Duration(minutes: 12 * (i + 1)));
      }
      entries.add(_SeedEntry(
        time: time,
        delta: row[3],
        reasonId: row[4],
        slot: row[5],
      ));
    }

    var sum = entries.fold<int>(0, (total, entry) => total + entry.delta);
    if (sum < 128) {
      final diff = 128 - sum;
      entries.add(_SeedEntry(
        time: base.subtract(const Duration(days: 30)),
        delta: diff,
        reasonId: Reason.special,
        slot: 1,
        estimated: true,
      ));
      sum = 128;
    }

    entries.sort((a, b) => a.time.compareTo(b.time));
    for (final entry in entries) {
      _appendTx(
        delta: entry.delta,
        reasonId: entry.reasonId,
        slot: entry.slot,
        ts: entry.time.millisecondsSinceEpoch ~/ 1000,
        estimated: entry.estimated,
      );
    }
    _totalPoints = sum;
  }
}

class _MockPet {
  _MockPet(
    this.slot, {
    this.petId = 0,
    this.name = '',
    this.element = PetElement.none,
    this.crc32 = 0,
    this.valid = false,
  });

  final int slot;
  final int petId;
  final String name;
  final int element;
  final int crc32;
  final bool valid;
}

/// 卡上 4 槽宠物书的内存态（进度字段随喂养变化，故可变）。
class _BookPet {
  _BookPet({
    required this.used,
    required this.petId,
    required this.element,
    required this.stage,
    required this.warmth,
    required this.growthXp,
  });

  factory _BookPet.empty() => _BookPet(
        used: false,
        petId: 0,
        element: PetElement.none,
        stage: PetStage.egg,
        warmth: 0,
        growthXp: 0,
      );

  bool used;
  int petId;
  int element;
  int stage;
  int warmth;
  int growthXp;
}

class _PendingUpload {
  _PendingUpload({
    required this.petId,
    required this.totalLength,
    required this.crc,
    required this.slot,
    required this.buffer,
    required this.received,
  });

  final int petId;
  final int totalLength;
  final int crc;
  final int slot;
  final Uint8List buffer;
  int received;
}

class _SeedEntry {
  _SeedEntry({
    required this.time,
    required this.delta,
    required this.reasonId,
    required this.slot,
    this.estimated = false,
  });

  final DateTime time;
  final int delta;
  final int reasonId;
  final int slot;
  final bool estimated;
}
