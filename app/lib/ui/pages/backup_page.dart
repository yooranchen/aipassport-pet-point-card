import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../services/backup/backup_crypto.dart';
import '../../services/backup/backup_service.dart';
import '../../services/backup/backup_snapshot.dart';
import '../../services/card_controller.dart';
import '../../services/share_service.dart';
import '../../theme/app_theme.dart';
import '../widgets/primary_button.dart';
import '../widgets/soft_card.dart';
import '../widgets/toast.dart';

/// 加密备份与恢复：把卡片数据加密导出为本地 `.apbk` 文件，再按需恢复。
class BackupPage extends StatefulWidget {
  const BackupPage({super.key, required this.controller, this.service});

  final CardController controller;

  /// 测试可注入（默认按当前偏好新建）。
  final BackupService? service;

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  late final BackupService _service;
  late final TextEditingController _codeController;

  bool _obscureCode = true;
  bool _savingCode = false;
  bool _localBusy = false;

  CardController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _service = widget.service ??
        BackupService(prefs: _controller.prefs, controller: _controller);
    _codeController = TextEditingController(text: _controller.prefs.backupCode);
  }

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------- 设置

  Future<void> _saveCode({bool resetToPin = false}) async {
    final value = resetToPin ? '' : _codeController.text.trim();
    if (!resetToPin && value.isNotEmpty && value.length < 4) {
      showToast(context, '备份码至少 4 位，建议用 6 位以上');
      return;
    }
    setState(() => _savingCode = true);
    await _controller.prefs.saveBackupCode(value);
    if (!mounted) return;
    setState(() => _savingCode = false);
    _codeController.text = _controller.prefs.backupCode;
    showToast(
      context,
      resetToPin ? '已改为与家长密码一致' : '家庭备份码已保存',
      success: true,
    );
  }

  // -------------------------------------------------------------- 本地

  Future<void> _exportLocal() async {
    if (_localBusy) return;
    setState(() => _localBusy = true);
    try {
      final snapshot = _service.captureSnapshot();
      final bytes = await _service.encryptSnapshot(snapshot: snapshot);
      final path = await ShareService.writeTempFile(
        _service.fileNameFor(snapshot),
        bytes,
        folder: 'backup',
      );
      if (!mounted) return;
      await ShareService.shareFiles(
        <String>[path],
        subject: '积分卡加密备份',
        text: '${snapshot.cardId} 的加密备份（${_sizeLabel(bytes.length)}）。\n'
            '恢复：App「备份与恢复 → 从本地备份文件恢复」，输入家庭备份码即可。',
        origin: _shareOrigin(),
      );
    } on BackupServiceException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } on BackupCryptoException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } on Object catch (error) {
      if (!mounted) return;
      showToast(context, '导出失败：$error');
    } finally {
      if (mounted) setState(() => _localBusy = false);
    }
  }

  Future<void> _importLocal() async {
    if (_localBusy) return;
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: true,
        dialogTitle: '选择 .apbk 备份文件',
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

    if (!mounted) return;
    if (!BackupCrypto.looksLikeContainer(bytes)) {
      showToast(context, '这不是积分卡备份文件（应为 .apbk）');
      return;
    }

    if (!mounted) return;
    final code = await _askBackupCode();
    if (code == null || !mounted) return;

    setState(() => _localBusy = true);
    try {
      final snapshot = await _service.decryptSnapshot(bytes: bytes, code: code);
      if (!mounted) return;
      await _restoreFrom(snapshot, source: '本地备份');
    } on BackupCryptoException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } on BackupServiceException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } finally {
      if (mounted) setState(() => _localBusy = false);
    }
  }

  Future<String?> _askBackupCode() async {
    final controller = TextEditingController(text: _service.backupCode);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('输入家庭备份码'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: '家庭备份码',
                hintText: '默认与家长密码一致',
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '备份码只在本机使用，不会上传；输错会提示「备份码不正确」。',
              style: AppTheme.hint.copyWith(fontSize: 12),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child:
                const Text('解密', style: TextStyle(color: AppColors.orangeDark)),
          ),
        ],
      ),
    );
    controller.dispose();
    final trimmed = result?.trim() ?? '';
    if (trimmed.isEmpty) {
      if (result != null && mounted) showToast(context, '请先输入家庭备份码');
      return null;
    }
    return trimmed;
  }

  // -------------------------------------------------------------- 恢复流程

  /// 预览 → 留安全快照 → 合并到 App → 询问是否写回卡片。
  Future<void> _restoreFrom(BackupSnapshot snapshot,
      {required String source}) async {
    if (_controller.cardState == null) {
      showToast(context, '请先连接卡片再恢复');
      return;
    }
    final preview = _service.previewOf(snapshot);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('$source · 恢复预览'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _PreviewRow(label: '备份时间', value: preview.backupTimeLabel),
              _PreviewRow(label: '总分', value: '${preview.backupPoints} 分'),
              _PreviewRow(label: '流水', value: '${preview.backupRecordCount} 条'),
              _PreviewRow(label: '宠物阶段', value: preview.backupStageLabel),
              const SizedBox(height: 10),
              Text(
                '本机当前：${preview.currentPoints} 分 · '
                '${preview.currentRecordCount} 条流水 · ${preview.currentStageLabel}',
                style: AppTheme.hint.copyWith(fontSize: 12),
              ),
              if (preview.warning.isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.dangerSoft,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const Icon(Icons.warning_amber_rounded,
                          size: 18, color: AppColors.danger),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          preview.warning,
                          style: AppTheme.body.copyWith(
                            fontSize: 12.5,
                            height: 1.45,
                            color: AppColors.danger,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                '恢复前会自动留一份「恢复前快照」，万一不对可以一键回退。',
                style: AppTheme.hint.copyWith(fontSize: 12),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              preview.isRollback ? '仍然恢复' : '确认恢复',
              style: const TextStyle(color: AppColors.orangeDark),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await _service.captureSafetySnapshot();
      await _service.applySnapshot(snapshot);
    } on BackupServiceException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
      return;
    }
    if (!mounted) return;
    setState(() {});
    showToast(context, '已恢复到 App，接着可以把这份数据写回卡片', success: true);
    await _askWriteBack();
  }

  Future<void> _askWriteBack() async {
    final writeBack = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('同时写回卡片？'),
        content: Text(
          '写回后，卡片上的积分、明细与宠物成长会和这次恢复的数据一致。\n\n'
          '卡片需处于「未绑定」状态，或在长按上键 5 秒打开的 30 秒重置窗口内。',
          style: AppTheme.body.copyWith(fontSize: 13, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child:
                const Text('稍后再说', style: TextStyle(color: AppColors.inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('立即写回',
                style: TextStyle(color: AppColors.orangeDark)),
          ),
        ],
      ),
    );
    if (writeBack != true || !mounted) return;

    var ok = false;
    try {
      ok = await _service.writeBackToCard();
    } on BackupServiceException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
      return;
    }
    if (!mounted) return;
    if (!ok) {
      showToast(context, _controller.lastError ?? '写回卡片失败');
      return;
    }
    showToast(context, '已写回卡片', success: true);
  }

  Future<void> _rollbackToSafety() async {
    final snapshot = _service.safetySnapshot;
    if (snapshot == null) {
      showToast(context, '没有可用的恢复前快照');
      return;
    }
    if (_controller.cardState == null) {
      showToast(context, '请先连接卡片再回退');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('回退到恢复前的数据'),
        content: Text(
          '${snapshot.exportedAtLabel}\n'
          '${snapshot.state.totalPoints} 分 · ${snapshot.recordCount} 条流水 · '
          '${snapshot.state.stageLabel}',
          style: AppTheme.body.copyWith(fontSize: 13, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('回退', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _service.applySnapshot(snapshot);
    if (!mounted) return;
    setState(() {});
    showToast(context, '已回退到恢复前的数据', success: true);
    await _askWriteBack();
  }

  // -------------------------------------------------------------- 工具

  Rect? _shareOrigin() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  static String _sizeLabel(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _controller.prefs;
    return Scaffold(
      backgroundColor: AppColors.cream,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 20, 0),
              child: PageHeader(
                title: '备份与恢复',
                onBack: () => Navigator.of(context).maybePop(),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                children: <Widget>[
                  Text(
                    '把积分卡里的积分、明细与宠物成长加密后存一份，换手机或卡片重置后能找回来。',
                    style: AppTheme.hint,
                  ),
                  const SizedBox(height: 18),
                  const _SectionLabel('备份码'),
                  SoftCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Text('家庭备份码',
                            style: AppTheme.body.copyWith(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            )),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _codeController,
                          obscureText: _obscureCode,
                          autocorrect: false,
                          decoration: InputDecoration(
                            hintText: '默认与家长密码一致',
                            hintStyle: AppTheme.hint.copyWith(fontSize: 12),
                            filled: true,
                            fillColor: AppColors.cream,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureCode
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                                size: 18,
                                color: AppColors.inkFaint,
                              ),
                              onPressed: () =>
                                  setState(() => _obscureCode = !_obscureCode),
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide:
                                  const BorderSide(color: AppColors.divider),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide:
                                  const BorderSide(color: AppColors.divider),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide:
                                  const BorderSide(color: AppColors.orange),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                prefs.usesParentPinAsBackupCode
                                    ? '当前跟家长密码一致'
                                    : '已单独设置（不影响家长密码）',
                                style: AppTheme.hint.copyWith(fontSize: 12),
                              ),
                            ),
                            if (!prefs.usesParentPinAsBackupCode)
                              TextButton(
                                onPressed: _savingCode
                                    ? null
                                    : () => _saveCode(resetToPin: true),
                                style: TextButton.styleFrom(
                                  foregroundColor: AppColors.inkSoft,
                                ),
                                child: const Text('恢复默认'),
                              ),
                            TextButton(
                              onPressed: _savingCode ? null : () => _saveCode(),
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.orangeDark,
                              ),
                              child: Text(_savingCode ? '保存中…' : '保存备份码'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  const _SectionLabel('本地备份'),
                  SoftCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Text(
                          '导出后是一个 .apbk 加密文件，可以发到微信收藏或存进文件。'
                          '恢复时选这个文件、输入备份码即可。',
                          style: AppTheme.hint.copyWith(fontSize: 12.5),
                        ),
                        const SizedBox(height: 14),
                        _SecondaryButton(
                          icon: Icons.ios_share,
                          label: '导出本地加密备份',
                          filled: true,
                          onTap: _localBusy ? null : _exportLocal,
                        ),
                        const SizedBox(height: 10),
                        _SecondaryButton(
                          icon: Icons.file_open_outlined,
                          label: '从本地备份文件恢复',
                          onTap: _localBusy ? null : _importLocal,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  const _SectionLabel('恢复安全'),
                  SoftCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Text(
                          _service.safetySnapshot == null
                              ? '每次恢复前会自动留一份「恢复前快照」，恢复错了可以一键回退。'
                              : '恢复前快照：'
                                  '${_service.safetySnapshot!.exportedAtLabel} · '
                                  '${_service.safetySnapshot!.state.totalPoints} 分 · '
                                  '${_service.safetySnapshot!.recordCount} 条流水',
                          style: AppTheme.hint.copyWith(fontSize: 12.5),
                        ),
                        if (_service.safetySnapshot != null) ...<Widget>[
                          const SizedBox(height: 10),
                          _SecondaryButton(
                            icon: Icons.undo,
                            label: '回退到恢复前的数据',
                            onTap: _rollbackToSafety,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    '加密说明：PBKDF2-HMAC-SHA256（10 万次）派生密钥，AES-256-GCM 加密并校验；'
                    '备份码错误或文件被改动都会直接拒绝，不会写入脏数据。',
                    style: AppTheme.hint.copyWith(fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 0, 0, 8),
      child: Text(
        text,
        style: AppTheme.body.copyWith(
          fontSize: 13.5,
          fontWeight: FontWeight.w700,
          color: AppColors.inkSoft,
        ),
      ),
    );
  }
}

class _SecondaryButton extends StatelessWidget {
  const _SecondaryButton({
    required this.icon,
    required this.label,
    this.onTap,
    this.filled = false,
  });

  final IconData icon;

  final String label;

  final VoidCallback? onTap;

  final bool filled;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 48,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: filled ? AppColors.orangeSoft : AppColors.cream,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: filled ? AppColors.orangeSoft : AppColors.divider,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon, size: 17, color: AppColors.orangeDark),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PreviewRow extends StatelessWidget {
  const _PreviewRow({required this.label, required this.value});

  final String label;

  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 72,
            child: Text(label, style: AppTheme.hint.copyWith(fontSize: 12.5)),
          ),
          Expanded(
            child: Text(
              value,
              style: AppTheme.body.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
