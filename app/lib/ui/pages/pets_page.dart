import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/protocol.dart';
import '../../models/pet_slot.dart';
import '../../services/card_controller.dart';
import '../../services/pet_assets.dart';
import '../../services/pet_transfer.dart';
import '../../services/share_service.dart';
import '../../theme/app_theme.dart';
import '../widgets/connection_status_bar.dart';
import '../widgets/pixel_pet.dart';
import '../widgets/soft_card.dart';
import '../widgets/toast.dart';

/// 宠物与仓库：阶段/成长进度、喂养、32 槽仓库、写入内置 .pet、切换与删除。
class PetsPage extends StatefulWidget {
  const PetsPage({
    super.key,
    required this.controller,
    this.onSettings,
  });

  final CardController controller;

  /// 设置入口；从主壳进来时才有。
  final VoidCallback? onSettings;

  @override
  State<PetsPage> createState() => _PetsPageState();
}

class _PetsPageState extends State<PetsPage> {
  int? _selectedSlot;

  /// 卡上固定 4 槽宠物书（0x15 逐个读取）。
  final List<PetBookSlot?> _book =
      List<PetBookSlot?>.filled(kCardPetSlotCount, null);
  bool _bookLoading = false;
  bool _loadedForAuth = false;

  CardController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadBook());
  }

  Future<void> _loadBook() async {
    if (!_controller.isReady || _bookLoading) return;
    _bookLoading = true;
    for (var slot = 0; slot < kCardPetSlotCount; slot++) {
      if (!mounted) break;
      final info = await _controller.fetchPetBookSlot(slot);
      if (!mounted) return;
      if (info != null) setState(() => _book[slot] = info);
    }
    if (mounted) setState(() => _bookLoading = false);
    _loadedForAuth = _controller.isAuthenticated;
  }

  String _petNameOf(int petId) {
    final builtIn = BuiltInPet.byPetId(petId);
    if (builtIn != null) return builtIn.name;
    for (final pet in _controller.pets) {
      if (pet.petId == petId && pet.name.isNotEmpty) return pet.name;
    }
    return '#$petId';
  }

  int _petElementOf(int petId) =>
      BuiltInPet.byPetId(petId)?.element ?? PetElement.none;

  Future<void> _feed() async {
    final outcome = await _controller.feed();
    if (!mounted) return;
    if (outcome == null) {
      showToast(context, _controller.lastError ?? '喂养失败，请重试');
      return;
    }
    if (outcome.evolved) {
      showToast(
        context,
        '宠物进化到${PetStage.labelOf(outcome.stage)}啦！',
        success: true,
      );
    } else {
      showToast(context, '喂养成功，成长 +${PetStage.feedXp(outcome.stage)}',
          success: true);
    }
    await _loadBook();
  }

  /// 点击卡上槽位：设为出战（0x16）。
  Future<void> _activateBookSlot(PetBookSlot slot) async {
    if (!slot.used || slot.active || _controller.busy) return;
    final ok = await _controller.setActivePetSlot(slot.slot);
    if (!mounted) return;
    showToast(
      context,
      ok ? '${_petNameOf(slot.petId)} 已出战' : (_controller.lastError ?? '切换失败'),
      success: ok,
    );
    if (ok) await _loadBook();
  }

  /// 仓库宠物放入卡上槽位（0x17）：先选槽，覆盖已有进度时二次确认。
  Future<void> _assignToBook(PetSlotInfo pet) async {
    final target = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const _SheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Row(
                  children: <Widget>[
                    Text('把「${pet.name}」放到卡上槽位',
                        style: AppTheme.body.copyWith(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        )),
                  ],
                ),
              ),
              for (var slot = 0; slot < kCardPetSlotCount; slot++)
                Builder(builder: (context) {
                  final current = _book[slot];
                  final occupied = current?.used ?? false;
                  final hasProgress = current != null &&
                      current.used &&
                      _slotHasProgress(current);
                  final title = occupied && current != null
                      ? '${slot + 1} 号槽 · ${_petNameOf(current.petId)}'
                      : '${slot + 1} 号槽 · 空槽位';
                  final subtitle = !occupied
                      ? '放入后从蛋开始成长'
                      : hasProgress
                          ? '已有成长进度，放入会重置'
                          : '仍是一颗蛋，放入会覆盖';
                  return ListTile(
                    leading: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: hasProgress
                            ? AppColors.dangerSoft
                            : AppColors.orangeSoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Center(
                        child: Text(
                          '${slot + 1}',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: hasProgress
                                ? AppColors.danger
                                : AppColors.orangeDark,
                          ),
                        ),
                      ),
                    ),
                    title: Text(title,
                        style: AppTheme.body.copyWith(
                          fontWeight: FontWeight.w600,
                        )),
                    subtitle: Text(subtitle,
                        style: AppTheme.hint.copyWith(
                          fontSize: 12,
                          color: hasProgress ? AppColors.danger : null,
                        )),
                    trailing: const Icon(Icons.arrow_forward_ios,
                        size: 14, color: AppColors.inkFaint),
                    onTap: () => Navigator.of(sheetContext).pop(slot),
                  );
                }),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (target == null || !mounted) return;

    final current = _book[target];
    if (current != null && shouldConfirmBookOverwrite(current, pet.petId)) {
      final confirmed = await _confirmReset(target, current);
      if (confirmed != true || !mounted) return;
    }

    final ok = await _controller.setPetBookSlot(target, pet.petId);
    if (!mounted) return;
    showToast(
      context,
      ok
          ? '「${pet.name}」已放入 ${target + 1} 号槽'
          : (_controller.lastError ?? '放入失败'),
      success: ok,
    );
    if (ok) {
      setState(() => _selectedSlot = null);
      await _loadBook();
    }
  }

  bool _slotHasProgress(PetBookSlot slot) {
    if (slot.stage > PetStage.egg) return true;
    return slot.warmth > 0 || slot.growthXp > 0;
  }

  Future<bool?> _confirmReset(int slot, PetBookSlot current) {
    final hasProgress = _slotHasProgress(current);
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('替换卡上宠物'),
        content: Text(
          hasProgress
              ? '${slot + 1} 号槽的「${_petNameOf(current.petId)}」已有成长进度，'
                  '替换后会从蛋重新开始，确定继续吗？'
              : '${slot + 1} 号槽已有一颗「${_petNameOf(current.petId)}」蛋，'
                  '替换后这颗蛋会被移除，确定继续吗？',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              hasProgress ? '替换并重置' : '替换',
              style: const TextStyle(color: AppColors.danger),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openWriteSheet() async {
    final pet = await showModalBottomSheet<BuiltInPet>(
      context: context,
      backgroundColor: AppColors.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const _SheetHandle(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Row(
                    children: <Widget>[
                      Text('写入内置宠物',
                          style: AppTheme.body.copyWith(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          )),
                      const Spacer(),
                      Text('占用 1 个仓库槽位',
                          style: AppTheme.hint.copyWith(fontSize: 11)),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 8),
                    children: <Widget>[
                      for (final item in BuiltInPet.all)
                        ListTile(
                          leading: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: Color(
                                PetElement.argbColors[item.element] ??
                                    0xFFFF9F43,
                              ),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(Icons.pets,
                                size: 20, color: Colors.white),
                          ),
                          title: Text(item.name,
                              style: AppTheme.body.copyWith(
                                fontWeight: FontWeight.w600,
                              )),
                          subtitle: Text(
                            '${item.elementLabel} · #${item.petId}',
                            style: AppTheme.hint.copyWith(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.arrow_forward_ios,
                              size: 14, color: AppColors.inkFaint),
                          onTap: () => Navigator.of(sheetContext).pop(item),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (pet == null || !mounted) return;
    final ok = await _controller.writeBuiltInPet(pet);
    if (!mounted) return;
    showToast(
      context,
      ok ? '${pet.name} 已写入卡片' : (_controller.lastError ?? '写入失败'),
      success: ok,
    );
  }

  Future<void> _delete(PetSlotInfo slot) async {
    // 该 pet_id 仍被卡上槽位引用时：出战中的禁止删除，其余会随删除一并清空。
    final refs = _book
        .whereType<PetBookSlot>()
        .where((b) => b.used && b.petId == slot.petId)
        .toList();
    final activeRef = refs.any((b) => b.active);

    if (activeRef) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: AppColors.card,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('无法删除'),
          content: Text('「${slot.name}」正在出战，请先在卡上切换到其他宠物再删除。'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('知道了',
                  style: TextStyle(color: AppColors.orangeDark)),
            ),
          ],
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('删除宠物'),
        content: Text(
          refs.isNotEmpty
              ? '确定删除「${slot.name}」吗？该槽位会被释放，'
                  '同时清空引用它的卡上槽位。'
              : '确定删除「${slot.name}」吗？该槽位会被释放。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await _controller.deletePet(slot.petId);
    if (!mounted) return;
    if (ok) {
      setState(() => _selectedSlot = null);
      // 删除会同时清空卡上书册里引用该宠物的非出战槽位，必须重新拉取书册，
      // 避免页面残留已删除宠物和错误的「已在其他卡槽」确认提示。
      await _loadBook();
      if (!mounted) return;
    }
    showToast(
      context,
      ok ? '已删除，槽位已释放' : (_controller.lastError ?? '删除失败'),
      success: ok,
    );
  }

  /// 从微信/文件里挑一个 `.pet`，校验后写入卡片。
  Future<void> _importPet() async {
    if (_controller.busy) return;
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: true,
        dialogTitle: '选择 .pet 宠物包',
      );
    } on Object catch (error) {
      if (!mounted) return;
      showToast(context, '打不开文件选择器：$error');
      return;
    }
    if (picked == null || picked.files.isEmpty) return;

    final file = picked.files.first;
    Uint8List? bytes = file.bytes;
    if (bytes == null) {
      final path = file.path;
      if (path == null) {
        if (!mounted) return;
        showToast(context, '读不到文件内容，请换一个文件再试');
        return;
      }
      try {
        bytes = await File(path).readAsBytes();
      } on Object catch (error) {
        if (!mounted) return;
        showToast(context, '读取文件失败：$error');
        return;
      }
    }

    final PetImportPreview preview;
    try {
      preview = inspectPetBytes(bytes);
    } on PetImportException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
      return;
    }

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('导入宠物包'),
        content: Text(
          '「${preview.name}」\n'
          '${preview.elementLabel}属性 · #${preview.petId} · ${preview.sizeLabel}\n'
          '共 ${preview.totalFrames} 帧动画\n\n'
          '写入后会占用 1 个仓库槽位（共 $kPetSlotCount 个）。',
          style: AppTheme.body.copyWith(fontSize: 13, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('写入卡片',
                style: TextStyle(color: AppColors.orangeDark)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final imported = await _controller.importPet(bytes);
    if (!mounted) return;
    if (imported == null) {
      showToast(context, _controller.lastError ?? '导入失败');
      return;
    }
    final target = _controller.isDemo ? '演示卡片' : '卡片';
    showToast(context, '「${imported.name}」已写入$target', success: true);
  }

  /// 分享内置 7 只宠物包（可从 assets 复制到临时目录后交给系统分享面板）。
  Future<void> _openShareSheet() async {
    final selection = await showModalBottomSheet<_PetShareSelection>(
      context: context,
      backgroundColor: AppColors.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const _SheetHandle(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Row(
                    children: <Widget>[
                      Text(
                        '分享宠物包',
                        style: AppTheme.body.copyWith(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '对方用「导入 .pet」收下',
                        style: AppTheme.hint.copyWith(fontSize: 11),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 8),
                    children: <Widget>[
                      ListTile(
                        leading: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: AppColors.orangeSoft,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(Icons.ios_share,
                              size: 19, color: AppColors.orangeDark),
                        ),
                        title: Text(
                          '全部 ${BuiltInPet.all.length} 只一起分享',
                          style: AppTheme.body.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          '一次发给对方，省得一只只发',
                          style: AppTheme.hint.copyWith(fontSize: 12),
                        ),
                        onTap: () => Navigator.of(sheetContext)
                            .pop(_PetShareSelection(BuiltInPet.all)),
                      ),
                      const Divider(height: 1, color: AppColors.divider),
                      for (final item in BuiltInPet.all)
                        ListTile(
                          leading: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: Color(
                                PetElement.argbColors[item.element] ??
                                    0xFFFF9F43,
                              ),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(Icons.pets,
                                size: 20, color: Colors.white),
                          ),
                          title: Text(
                            item.name,
                            style: AppTheme.body.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            '${item.elementLabel} · #${item.petId}',
                            style: AppTheme.hint.copyWith(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.ios_share,
                              size: 18, color: AppColors.inkFaint),
                          onTap: () => Navigator.of(sheetContext)
                              .pop(_PetShareSelection(<BuiltInPet>[item])),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (selection == null || !mounted) return;
    await _sharePets(selection.pets);
  }

  Future<void> _sharePets(List<BuiltInPet> pets) async {
    try {
      final paths = <String>[];
      for (final pet in pets) {
        final bytes = await pet.load();
        paths.add(await ShareService.writeTempFile(
          petShareFileName(pet.petId, pet.name),
          bytes,
          folder: 'pets',
        ));
      }
      if (!mounted) return;
      final names = pets.map((pet) => '「${pet.name}」').join('、');
      await ShareService.shareFiles(
        paths,
        subject: pets.length == 1 ? '送你一只积分卡宠物' : '送你 ${pets.length} 只积分卡宠物',
        text: '$names\n'
            '在 App 的「宠物与仓库 → 导入 .pet 文件」里就能收下～',
        origin: _shareOrigin(),
      );
    } on Object catch (error) {
      if (!mounted) return;
      showToast(context, '分享失败：$error');
    }
  }

  Rect? _shareOrigin() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          // 解锁后若还没在鉴权态下拉取过宠物书，补拉一次。
          if (_controller.isAuthenticated && !_loadedForAuth && !_bookLoading) {
            WidgetsBinding.instance.addPostFrameCallback((_) => _loadBook());
          }
          final progress = _controller.uploadProgress;
          PetSlotInfo? selected;
          for (final pet in _controller.pets) {
            if (pet.slot == _selectedSlot) selected = pet;
          }
          return Column(
            children: <Widget>[
              if (widget.onSettings != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 14, 0),
                  child: ConnectionStatusBar(
                    controller: _controller,
                    onSettings: widget.onSettings!,
                  ),
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  20,
                  widget.onSettings == null ? 14 : 6,
                  16,
                  6,
                ),
                child: Row(
                  children: <Widget>[
                    Text('宠物与仓库', style: AppTheme.title),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _controller.busy ? null : _openWriteSheet,
                      icon: const Icon(Icons.add_circle_outline, size: 18),
                      label: const Text('写入宠物'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.orangeDark,
                        textStyle: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 2),
                child: Row(
                  children: <Widget>[
                    _ActionChip(
                      icon: Icons.folder_open,
                      label: '导入 .pet 文件',
                      onTap: _controller.busy ? null : _importPet,
                    ),
                    const SizedBox(width: 8),
                    _ActionChip(
                      icon: Icons.ios_share,
                      label: '分享宠物包',
                      onTap: _openShareSheet,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (progress != null) ...<Widget>[
                        _UploadBanner(progress: progress),
                        const SizedBox(height: 12),
                      ],
                      _BookCard(
                        slots: _book,
                        loading: _bookLoading,
                        busy: _controller.busy,
                        petNameOf: _petNameOf,
                        petElementOf: _petElementOf,
                        onTapSlot: _activateBookSlot,
                      ),
                      const SizedBox(height: 14),
                      _CurrentPetCard(
                        controller: _controller,
                        onFeed: _feed,
                      ),
                      const SizedBox(height: 16),
                      _WarehouseCard(
                        pets: _controller.pets,
                        selectedSlot: _selectedSlot,
                        onSelect: (slot) => setState(
                          () => _selectedSlot =
                              _selectedSlot == slot.slot ? null : slot.slot,
                        ),
                      ),
                      if (selected != null) ...<Widget>[
                        const SizedBox(height: 12),
                        _SlotActions(
                          slot: selected,
                          busy: _controller.busy,
                          onAssign: _assignToBook,
                          onDelete: _delete,
                        ),
                      ],
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          const Icon(Icons.info_outline,
                              size: 14, color: AppColors.inkFaint),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              '卡上固定 $kCardPetSlotCount 只宠物，各自独立成长；'
                              '换宠物从下方仓库放入槽位',
                              style: AppTheme.hint.copyWith(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CurrentPetCard extends StatelessWidget {
  const _CurrentPetCard({required this.controller, required this.onFeed});

  final CardController controller;
  final VoidCallback onFeed;

  @override
  Widget build(BuildContext context) {
    final element = controller.petElement;
    final stage = controller.petStage;
    final pet = BuiltInPet.byElement(element);
    final goal = PetStage.stageGoal(stage);
    final xp = controller.growthXp;
    final isEgg = stage == PetStage.egg;
    final progress = goal == 0 ? 1.0 : (xp / goal).clamp(0.0, 1.0);
    final canFeed = goal > 0 && !controller.busy;

    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          PixelPet(element: element, stage: stage, size: 96),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        pet?.name ?? '待孵化',
                        style: AppTheme.body.copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.orangeSoft,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        PetStage.labelOf(stage),
                        style: const TextStyle(
                          fontSize: 10,
                          color: AppColors.orangeDark,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Text(isEgg ? '孵化温暖' : '成长进度',
                        style: AppTheme.hint.copyWith(fontSize: 11)),
                    const Spacer(),
                    Text(
                      goal == 0
                          ? '已满级'
                          : isEgg
                              ? '$xp%'
                              : '$xp / $goal',
                      style: AppTheme.hint.copyWith(fontSize: 11),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 8,
                    backgroundColor: AppColors.creamDeep,
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      AppColors.orange,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                GestureDetector(
                  onTap: canFeed ? onFeed : null,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: canFeed ? AppColors.mint : AppColors.divider,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.restaurant,
                          size: 14,
                          color: canFeed ? Colors.white : AppColors.inkFaint,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          goal == 0
                              ? '已是最终形态'
                              : '喂养 -${PetStage.feedCost(stage)}分',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: canFeed ? Colors.white : AppColors.inkFaint,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BookCard extends StatelessWidget {
  const _BookCard({
    required this.slots,
    required this.loading,
    required this.busy,
    required this.petNameOf,
    required this.petElementOf,
    required this.onTapSlot,
  });

  final List<PetBookSlot?> slots;
  final bool loading;
  final bool busy;
  final String Function(int petId) petNameOf;
  final int Function(int petId) petElementOf;
  final ValueChanged<PetBookSlot> onTapSlot;

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '卡上宠物',
                style: AppTheme.body.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Text('固定 $kCardPetSlotCount 只 · 点格出战',
                  style: AppTheme.hint.copyWith(fontSize: 11)),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (var i = 0; i < kCardPetSlotCount; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: 8),
                Expanded(
                  child: _BookCell(
                    slot: i < slots.length ? slots[i] : null,
                    loading: loading && slots[i] == null,
                    name: slots[i]?.used == true
                        ? petNameOf(slots[i]!.petId)
                        : '',
                    element: slots[i]?.used == true
                        ? petElementOf(slots[i]!.petId)
                        : PetElement.none,
                    enabled: !busy,
                    onTap: onTapSlot,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _BookCell extends StatelessWidget {
  const _BookCell({
    required this.slot,
    required this.loading,
    required this.name,
    required this.element,
    required this.enabled,
    required this.onTap,
  });

  final PetBookSlot? slot;
  final bool loading;
  final String name;
  final int element;
  final bool enabled;
  final ValueChanged<PetBookSlot> onTap;

  @override
  Widget build(BuildContext context) {
    final info = slot;
    final used = info?.used ?? false;
    final active = info?.active ?? false;
    final borderColor = active ? AppColors.orange : AppColors.divider;
    final background = active
        ? AppColors.orangeSoft
        : used
            ? AppColors.cream
            : Colors.transparent;

    return GestureDetector(
      onTap: used && !active && enabled && slot != null
          ? () => onTap(slot!)
          : null,
      child: Container(
        constraints: const BoxConstraints(minHeight: 132),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: borderColor,
            width: active ? 2 : 1,
          ),
        ),
        child: !used
            ? Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    loading ? Icons.hourglass_top : Icons.add,
                    size: 18,
                    color: AppColors.inkFaint,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    loading ? '读取中' : '空槽位',
                    style: AppTheme.hint.copyWith(fontSize: 10),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '仓库放入',
                    style: AppTheme.hint.copyWith(fontSize: 9),
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SizedBox(
                    height: 46,
                    child: Stack(
                      alignment: Alignment.center,
                      children: <Widget>[
                        PixelPet(
                            element: element, stage: slot!.stage, size: 44),
                        if (active)
                          Positioned(
                            right: 0,
                            top: 0,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: AppColors.orange,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Text(
                                '出战',
                                style: TextStyle(
                                  fontSize: 8,
                                  height: 1.2,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: AppTheme.body.copyWith(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    PetStage.labelOf(slot!.stage),
                    style: AppTheme.hint.copyWith(fontSize: 9),
                  ),
                  const SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: slot!.progress,
                      minHeight: 5,
                      backgroundColor: AppColors.creamDeep,
                      valueColor: const AlwaysStoppedAnimation<Color>(
                        AppColors.orange,
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    slot!.progressLabel,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 8.5,
                      color: active ? AppColors.orangeDark : AppColors.inkSoft,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _WarehouseCard extends StatelessWidget {
  const _WarehouseCard({
    required this.pets,
    required this.selectedSlot,
    required this.onSelect,
  });

  final List<PetSlotInfo> pets;
  final int? selectedSlot;
  final ValueChanged<PetSlotInfo> onSelect;

  @override
  Widget build(BuildContext context) {
    final bySlot = <int, PetSlotInfo>{
      for (final pet in pets) pet.slot: pet,
    };
    final used = pets.where((pet) => pet.used).length;

    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '宠物仓库',
                style: AppTheme.body.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Text('$used / $kPetSlotCount',
                  style: AppTheme.hint.copyWith(fontSize: 11)),
              const Spacer(),
              Text('点选后放入卡上', style: AppTheme.hint.copyWith(fontSize: 11)),
            ],
          ),
          const SizedBox(height: 12),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 8,
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
            ),
            itemCount: kPetSlotCount,
            itemBuilder: (context, index) {
              final slot = bySlot[index] ?? PetSlotInfo.empty(index);
              return _SlotCell(
                slot: slot,
                selected: selectedSlot == index,
                onTap: slot.used ? () => onSelect(slot) : null,
              );
            },
          ),
        ],
      ),
    );
  }
}

class _SlotCell extends StatelessWidget {
  const _SlotCell({
    required this.slot,
    required this.selected,
    required this.onTap,
  });

  final PetSlotInfo slot;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette =
        AppColors.pastel[(slot.petId + slot.slot) % AppColors.pastel.length];
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: slot.used ? palette : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? AppColors.orange
                : (slot.used ? Colors.transparent : AppColors.divider),
            width: selected ? 2 : 1,
          ),
        ),
        child: slot.used
            ? Center(
                child: Icon(
                  Icons.pets,
                  size: 15,
                  color: AppColors.ink.withValues(alpha: 0.55),
                ),
              )
            : Center(
                child: Text(
                  '${slot.slot + 1}',
                  style: const TextStyle(
                    fontSize: 9,
                    color: AppColors.inkFaint,
                  ),
                ),
              ),
      ),
    );
  }
}

class _SlotActions extends StatelessWidget {
  const _SlotActions({
    required this.slot,
    required this.busy,
    required this.onAssign,
    required this.onDelete,
  });

  final PetSlotInfo? slot;
  final bool busy;
  final ValueChanged<PetSlotInfo> onAssign;
  final ValueChanged<PetSlotInfo> onDelete;

  @override
  Widget build(BuildContext context) {
    final target = slot;
    if (target == null) return const SizedBox.shrink();
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        children: <Widget>[
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                target.name.isEmpty ? '未命名宠物' : target.name,
                style: AppTheme.body.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(
                '槽位 ${target.slot + 1} · #${target.petId}',
                style: AppTheme.hint.copyWith(fontSize: 11),
              ),
            ],
          ),
          const Spacer(),
          TextButton(
            onPressed: busy ? null : () => onDelete(target),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.danger,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('删除', style: TextStyle(fontSize: 13)),
          ),
          const SizedBox(width: 4),
          FilledButton(
            onPressed: busy ? null : () => onAssign(target),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.orange,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text('放入卡上', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
  }
}

class _UploadBanner extends StatelessWidget {
  const _UploadBanner({required this.progress});

  final double progress;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: AppColors.orangeSoft,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(Icons.cloud_upload_outlined,
                  size: 16, color: AppColors.orangeDark),
              const SizedBox(width: 8),
              Text(
                '正在写入宠物… ${(progress * 100).round()}%',
                style: AppTheme.body.copyWith(
                  fontSize: 13,
                  color: AppColors.orangeDark,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: Colors.white,
              valueColor: const AlwaysStoppedAnimation<Color>(AppColors.orange),
            ),
          ),
        ],
      ),
    );
  }
}

class _SheetHandle extends StatelessWidget {
  const _SheetHandle();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 6),
      child: Container(
        width: 40,
        height: 4,
        decoration: BoxDecoration(
          color: AppColors.divider,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}

/// 分享面板的返回值：要分享的宠物列表（1 只或全部）。
class _PetShareSelection {
  const _PetShareSelection(this.pets);

  final List<BuiltInPet> pets;
}

/// 页头的圆角胶囊按钮（导入 / 分享）。
class _ActionChip extends StatelessWidget {
  const _ActionChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final color = enabled ? AppColors.orangeDark : AppColors.inkFaint;
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 38,
          decoration: BoxDecoration(
            color: enabled ? AppColors.orangeSoft : AppColors.creamDeep,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
