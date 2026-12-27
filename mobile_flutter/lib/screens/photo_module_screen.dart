import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';
import 'photo/photo_archive_tab.dart';
import 'photo/photo_camera_tab.dart';
import 'photo/photo_export_tab.dart';
import 'photo/photo_tags_tab.dart';

class PhotoModuleScreen extends StatefulWidget {
  final AppState appState;
  final int initialTab; // 0: 拍摄, 1: 归档, 2: 标签, 3: 导出

  const PhotoModuleScreen({super.key, required this.appState, this.initialTab = 0});

  @override
  State<PhotoModuleScreen> createState() => _PhotoModuleScreenState();
}

class _PhotoModuleScreenState extends State<PhotoModuleScreen> {
  late int _subTab = widget.initialTab;

  void _selectSubTab(int idx) {
    if (_subTab == idx) return;
    setState(() => _subTab = idx);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final isDark = _subTab == 0;
        return Scaffold(
          backgroundColor: isDark ? SketchColors.darkCanvas : SketchColors.paper,
          appBar: AppBar(
            backgroundColor: isDark ? SketchColors.darkCanvas : SketchColors.paper,
            foregroundColor: isDark ? SketchColors.surface : SketchColors.ink,
            title: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _subTabBtn(0, '拍摄', isDark),
                  _subTabBtn(1, '归档 ${widget.appState.currentProjectPhotos.length}', isDark),
                  _subTabBtn(2, '标签', isDark),
                  _subTabBtn(3, '导出', isDark),
                ],
              ),
            ),
            centerTitle: true,
          ),
          body: switch (_subTab) {
            0 => PhotoCameraTab(appState: widget.appState, onSwitchTab: _selectSubTab),
            1 => SketchPaperBackground(child: PhotoArchiveTab(appState: widget.appState)),
            2 => SketchPaperBackground(child: PhotoTagsTab(appState: widget.appState)),
            _ => SketchPaperBackground(child: PhotoExportTab(appState: widget.appState)),
          },
        );
      },
    );
  }

  Widget _subTabBtn(int idx, String label, bool isDark) {
    final active = _subTab == idx;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () => _selectSubTab(idx),
      child: Container(
        constraints: const BoxConstraints(minHeight: 34),
        alignment: Alignment.center,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? (isDark ? SketchColors.surface : SketchColors.photo) : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: active && !isDark ? Border.all(color: SketchColors.stroke, width: 1.2) : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active
                ? (isDark ? SketchColors.darkCanvas : Colors.white)
                : (isDark ? const Color(0xFFD6CEC2) : SketchColors.muted),
          ),
        ),
      ),
    );
  }
}
