import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams, XFile;

import '../services/export_service.dart';
import '../services/file_storage_service.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';

class SettingsScreen extends StatefulWidget {
  final AppState appState;

  const SettingsScreen({super.key, required this.appState});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final ExportService _exportService = ExportService();
  StorageSummary? _storage;
  bool _loadingStorage = false;
  bool _clearingExports = false;
  bool _clearingOriginals = false;
  bool _exportingBackup = false;
  bool _importingBackup = false;

  @override
  void initState() {
    super.initState();
    _refreshStorage();
  }

  Future<void> _refreshStorage() async {
    setState(() => _loadingStorage = true);
    try {
      final summary = await FileStorageService.computeSummary();
      if (mounted) setState(() => _storage = summary);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingStorage = false);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _switchProjectSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: SketchColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('切换当前项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: SketchColors.ink)),
              const SizedBox(height: 10),
              for (final p in widget.appState.projects)
                ListTile(
                  title: Text(p, overflow: TextOverflow.ellipsis),
                  trailing: p == widget.appState.activeProject ? const Icon(Icons.check, size: 18, color: SketchColors.lan) : null,
                  onTap: () {
                    widget.appState.switchProject(p);
                    Navigator.pop(ctx);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editDeviceName() async {
    final ctrl = TextEditingController(text: widget.appState.deviceName);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('本机设备名称', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(hintText: '用于局域网收发时标识发送者'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && res.trim().isNotEmpty && mounted) {
      widget.appState.updateSettings(deviceName: res.trim());
      _toast('已更新本机名称');
    }
  }

  Future<void> _editLanPort() async {
    final ctrl = TextEditingController(text: '${widget.appState.lanDefaultPort}');
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('局域网默认端口', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(hintText: '1 ~ 65535，默认 8765'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && res.trim().isNotEmpty && mounted) {
      final p = int.tryParse(res.trim());
      if (p == null || p < 1 || p > 65535) {
        _toast('端口无效，请输入 1 ~ 65535');
        return;
      }
      widget.appState.updateSettings(lanDefaultPort: p);
      _toast('默认端口已设为 $p');
    }
  }

  Future<void> _editWatermarkCustomText() async {
    final ctrl = TextEditingController(text: widget.appState.watermarkCustomText);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义水印附注', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(hintText: '如：张三 · 弱电实施组（留空则不显示）'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && mounted) {
      widget.appState.updateSettings(watermarkCustomText: res.trim());
      _toast('已更新水印附注');
    }
  }

  Future<void> _exportCompleteZipBackup() async {
    if (_exportingBackup) return;
    setState(() => _exportingBackup = true);
    try {
      final jsonStr = widget.appState.exportFullBackupJson();
      final f = await _exportService.exportCompleteBackupZip(stateJson: jsonStr);
      await SharePlus.instance.share(
        ShareParams(files: [XFile(f.path)], text: '小华实施 完整数据备份（含照片与文件实体）'),
      );
      await _refreshStorage();
    } catch (e) {
      _toast('导出完整备份失败：$e');
    } finally {
      if (mounted) setState(() => _exportingBackup = false);
    }
  }

  Future<void> _importCompleteZipBackup() async {
    if (_importingBackup) return;
    final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['zip']);
    if (picked == null || picked.path == null || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从完整备份恢复', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Text('将从「${picked.name}」解压恢复全部照片、文件实体、标签模板、便签与设备配置，并覆盖当前状态，是否继续？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认恢复')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _importingBackup = true);
    try {
      final rewrittenJson = await _exportService.importCompleteBackupZip(File(picked.path!));
      widget.appState.importFullBackupJson(rewrittenJson);
      await _refreshStorage();
      _toast('已成功恢复完整备份与实体文件');
    } catch (e) {
      _toast('恢复失败：$e');
    } finally {
      if (mounted) setState(() => _importingBackup = false);
    }
  }

  Future<void> _exportJsonConfigBackup() async {
    if (_exportingBackup) return;
    setState(() => _exportingBackup = true);
    try {
      final jsonStr = widget.appState.exportFullBackupJson();
      final f = await _exportService.exportFullBackupFile(jsonStr);
      await SharePlus.instance.share(
        ShareParams(files: [XFile(f.path)], text: '小华实施 配置与记录备份（不含照片与文件实体）'),
      );
      await _refreshStorage();
    } catch (e) {
      _toast('导出配置备份失败：$e');
    } finally {
      if (mounted) setState(() => _exportingBackup = false);
    }
  }

  Future<void> _importJsonConfigBackup() async {
    if (_importingBackup) return;
    final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['json']);
    if (picked == null || picked.path == null || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从配置备份恢复', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Text('将从「${picked.name}」恢复项目、标签模板、便签与设备配置（不含照片与文件实体），并覆盖当前配置，是否继续？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认恢复')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _importingBackup = true);
    try {
      final raw = await File(picked.path!).readAsString();
      widget.appState.importFullBackupJson(raw);
      _toast('已成功恢复配置与记录');
    } catch (e) {
      _toast('恢复失败：$e');
    } finally {
      if (mounted) setState(() => _importingBackup = false);
    }
  }

  Future<void> _clearExports() async {
    if (_clearingExports) return;
    setState(() => _clearingExports = true);
    try {
      final count = await FileStorageService.clearTemporaryExports();
      await _refreshStorage();
      _toast(count > 0 ? '已清理 $count 个临时导出文件' : '暂无可清理的临时导出文件');
    } finally {
      if (mounted) setState(() => _clearingExports = false);
    }
  }

  Future<void> _clearPhotoOriginals() async {
    if (_clearingOriginals) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理水印原图缓存', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: const Text('已归档的带水印照片会完整保留，仅删除用于拍后改标签重绘水印的无水印原图副本，是否继续？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认清理')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearingOriginals = true);
    try {
      final count = await FileStorageService.clearPhotoOriginals();
      widget.appState.clearPhotoOriginalRefs();
      await _refreshStorage();
      _toast(count > 0 ? '已清理 $count 张原图缓存' : '暂无可清理的水印原图缓存');
    } finally {
      if (mounted) setState(() => _clearingOriginals = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.appState;
    return SketchPaperBackground(
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Row(
                children: [
                  const CompanyLogoBadge(size: 40),
                  const SizedBox(width: 11),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '小华实施',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: SketchColors.ink),
                        ),
                        Text(
                          '设置与本机工程偏好',
                          style: TextStyle(fontSize: 11.5, color: SketchColors.muted),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: SketchColors.lanSoft,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: SketchColors.lan, width: 1.2),
                    ),
                    child: const Text(
                      'v${AppState.appVersion}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        fontFamily: 'monospace',
                        color: SketchColors.lan,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            _sectionTitle('项目与局域网', SketchColors.lan),
            _card(
              accent: SketchColors.lan,
              children: [
                ListTile(
                  title: const Text('当前项目', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(
                          st.activeProject,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, color: SketchColors.muted),
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.chevron_right, size: 18, color: SketchColors.muted),
                    ],
                  ),
                  onTap: _switchProjectSheet,
                ),
                const Divider(height: 1),
                ListTile(
                  title: const Text('本机设备名称', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('局域网收发时作为发送者显示', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(st.deviceName, style: const TextStyle(fontSize: 13, color: SketchColors.muted)),
                      const SizedBox(width: 4),
                      const Icon(Icons.chevron_right, size: 18, color: SketchColors.muted),
                    ],
                  ),
                  onTap: _editDeviceName,
                ),
                const Divider(height: 1),
                ListTile(
                  title: const Text('局域网默认端口', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('UDP 发现端口固定为 8766 / 8767', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('${st.lanDefaultPort}', style: const TextStyle(fontSize: 13, color: SketchColors.muted, fontFamily: 'monospace')),
                      const SizedBox(width: 4),
                      const Icon(Icons.chevron_right, size: 18, color: SketchColors.muted),
                    ],
                  ),
                  onTap: _editLanPort,
                ),
              ],
            ),
            const SizedBox(height: 16),

            _sectionTitle('拍照与水印', SketchColors.photo),
            _card(
              accent: SketchColors.photo,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('JPEG 压缩画质', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final (q, label) in const [(75, '省空间 75%'), (85, '均衡 85%'), (95, '高清 95%')])
                            ChoiceChip(
                              label: Text(
                                label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: st.photoJpegQuality == q ? Colors.white : SketchColors.ink,
                                ),
                              ),
                              selected: st.photoJpegQuality == q,
                              selectedColor: SketchColors.photo,
                              backgroundColor: SketchColors.paper,
                              side: BorderSide(
                                color: st.photoJpegQuality == q ? SketchColors.photo : SketchColors.softLine,
                                width: 1.2,
                              ),
                              showCheckmark: false,
                              onSelected: (_) => st.updateSettings(photoJpegQuality: q),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  title: const Text('水印包含拍摄日期与时间', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('开启水印拍照时自动烧录到照片左下角', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                  value: st.watermarkShowTime,
                  onChanged: (v) => st.updateSettings(watermarkShowTime: v),
                ),
                const Divider(height: 1),
                ListTile(
                  title: const Text('自定义水印附注', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: Text(
                    st.watermarkCustomText.isEmpty ? '未设置（点击可添加实施人/公司信息）' : st.watermarkCustomText,
                    style: const TextStyle(fontSize: 12, color: SketchColors.muted),
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 18, color: SketchColors.muted),
                  onTap: _editWatermarkCustomText,
                ),
              ],
            ),
            const SizedBox(height: 16),

            _sectionTitle('存储空间与数据备份', SketchColors.notes),
            _card(
              accent: SketchColors.notes,
              children: [
                ListTile(
                  title: const Text('本地存储占用', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: _storage == null
                      ? Text(_loadingStorage ? '正在统计...' : '点击刷新统计', style: const TextStyle(fontSize: 12, color: SketchColors.muted))
                      : Text(
                          '照片 ${FileStorageService.formatBytes(_storage!.photoBytes)} (${_storage!.photoFiles}) · '
                          '原图缓存 ${FileStorageService.formatBytes(_storage!.originalPhotoBytes)} (${_storage!.originalPhotoFiles}) · '
                          '文件 ${FileStorageService.formatBytes(_storage!.managedBytes + _storage!.lanDownloadBytes)} · '
                          '导出包 ${FileStorageService.formatBytes(_storage!.exportBytes)}',
                          style: const TextStyle(fontSize: 12, color: SketchColors.muted, height: 1.4),
                        ),
                  trailing: IconButton(
                    tooltip: '刷新空间统计',
                    icon: _loadingStorage
                        ? const NestedSquareLoader(size: 18, strokeWidth: 2.0)
                        : const Icon(Icons.refresh, size: 18, color: SketchColors.lan),
                    onPressed: _loadingStorage ? null : _refreshStorage,
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.auto_fix_high_outlined, size: 20, color: SketchColors.photo),
                  title: const Text('清理水印原图缓存', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('保留归档照片，释放拍后改标签重绘用的无水印原图', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                  trailing: _clearingOriginals ? const NestedSquareLoader(size: 18, strokeWidth: 2.0) : null,
                  onTap: _clearingOriginals ? null : _clearPhotoOriginals,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined, size: 20, color: SketchColors.notes),
                  title: const Text('清理临时导出包 (.zip / .json)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('不会影响已归档照片与文件管理数据', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                  trailing: _clearingExports ? const NestedSquareLoader(size: 18, strokeWidth: 2.0) : null,
                  onTap: _clearingExports ? null : _clearExports,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.archive_outlined, size: 20, color: SketchColors.lan),
                  title: const Text('导出完整数据备份 (.zip)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('包含全部照片、原图、托管文件、项目与标签模板', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                  trailing: _exportingBackup ? const NestedSquareLoader(size: 18, strokeWidth: 2.0) : null,
                  onTap: _exportingBackup ? null : _exportCompleteZipBackup,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.unarchive_outlined, size: 20, color: SketchColors.photo),
                  title: const Text('从完整备份恢复 (.zip)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('自动解压并重映射照片与文件实体路径', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                  trailing: _importingBackup ? const NestedSquareLoader(size: 18, strokeWidth: 2.0) : null,
                  onTap: _importingBackup ? null : _importCompleteZipBackup,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.backup_outlined, size: 20, color: SketchColors.muted),
                  title: const Text('仅导出配置与记录 (.json)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('不含照片与文件实体，适合轻量迁移模板与便签', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                  onTap: _exportingBackup ? null : _exportJsonConfigBackup,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.restore_outlined, size: 20, color: SketchColors.muted),
                  title: const Text('从配置备份恢复 (.json)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('仅恢复配置元数据（不含图片与文件实体）', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                  onTap: _importingBackup ? null : _importJsonConfigBackup,
                ),
              ],
            ),
            const SizedBox(height: 16),

            _sectionTitle('关于', SketchColors.files),
            _card(
              accent: SketchColors.files,
              children: const [
                ListTile(
                  title: Text('应用名称', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  trailing: Text('小华实施', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: SketchColors.ink)),
                ),
                Divider(height: 1),
                ListTile(
                  title: Text('版本', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  trailing: Text('v${AppState.appVersion}', style: TextStyle(fontSize: 13, color: SketchColors.muted, fontFamily: 'monospace')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String title, Color dotColor) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: dotColor, borderRadius: BorderRadius.circular(2)),
          ),
          const SizedBox(width: 7),
          Text(title, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: SketchColors.muted)),
        ],
      ),
    );
  }

  Widget _card({required List<Widget> children, Color? accent}) {
    return SketchCard(
      accentStripeColor: accent,
      child: Column(children: children),
    );
  }
}
