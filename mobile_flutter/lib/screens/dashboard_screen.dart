import 'package:flutter/material.dart';

import '../services/lan_service.dart';
import '../services/report_generator_service.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';
import 'blueprint_screen.dart';
import 'files_screen.dart';
import 'inspection_screen.dart';
import 'photo_module_screen.dart';

/// Project Command Dashboard (作战台 · Bottom Tab 2).
class DashboardScreen extends StatefulWidget {
  final AppState appState;

  const DashboardScreen({super.key, required this.appState});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final LanService _lan = LanService();
  bool _syncing = false;

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _syncSnapshot() async {
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      _toast('请先在「工具箱 → 局域网传输」连接电脑端');
      return;
    }
    setState(() => _syncing = true);
    try {
      final md = ReportGeneratorService.generateDeliveryMarkdown(widget.appState);
      await _lan.pushProjectSnapshot(dev, widget.appState.buildProjectSnapshotPayload(reportMarkdown: md));
      _toast('已同步项目实时看板至 ${dev.name}');
    } catch (e) {
      _toast('同步失败：$e');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final st = widget.appState;
        final summary = st.projectHealthSummary();
        final photos = st.currentProjectPhotos;
        final tagCounts = <String, int>{};
        for (final p in photos) {
          final k = p.nonEmptyTags.isNotEmpty ? p.nonEmptyTags.first : '未分类';
          tagCounts[k] = (tagCounts[k] ?? 0) + 1;
        }
        final maxTag = tagCounts.values.fold<int>(1, (m, v) => v > m ? v : m);

        final gaps = <(String, String, Color, VoidCallback)>[];
        if (summary.highDefects > 0) {
          gaps.add((
            '存在 ${summary.highDefects} 项紧急未闭环隐患',
            '点击进入整改闭环',
            SketchColors.danger,
            () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => InspectionScreen(appState: st, initialTab: 1))),
          ));
        }
        if (summary.checklistFailed > 0) {
          gaps.add((
            '验收清单有 ${summary.checklistFailed} 项异常',
            '建议复测或转隐患单',
            SketchColors.warning,
            () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => InspectionScreen(appState: st, initialTab: 0))),
          ));
        }
        if (summary.pinIssueCount > 0) {
          gaps.add((
            '图纸上有 ${summary.pinIssueCount} 个异常点位',
            '点击定位平面图',
            SketchColors.blueprint,
            () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => BlueprintScreen(appState: st, initialTab: 0))),
          ));
        }
        if (!summary.signed) {
          gaps.add((
            '尚未完成现场手写签收',
            '进入签收报告工坊采集',
            SketchColors.inspect,
            () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => InspectionScreen(appState: st, initialTab: 2))),
          ));
        }

        return SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 26),
            children: [
              Row(
                children: [
                  const SketchIconBadge(
                    icon: Icons.insights_rounded,
                    color: SketchColors.inspect,
                    fillColor: SketchColors.inspectSoft,
                    size: 40,
                    iconSize: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('项目作战台', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                        Text(
                          st.activeProject,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, color: SketchColors.muted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Hero readiness ring card
              SketchCard(
                accentStripeColor: SketchColors.inspect,
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    SketchProgressRing(
                      progress: summary.readinessScore,
                      size: 88,
                      strokeWidth: 8.5,
                      color: summary.readinessScore >= 0.8 ? SketchColors.photo : SketchColors.inspect,
                      subtitle: '就绪度',
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            summary.readinessScore >= 0.8 ? '接近可交付状态' : '实施推进中',
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '待办 ${summary.pendingTodos} · 未闭环 ${summary.openDefects} · ${summary.signed ? "已签收" : "待签收"}',
                            style: const TextStyle(fontSize: 11.5, color: SketchColors.muted),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                  minimumSize: const Size(0, 30),
                                ),
                                onPressed: () {
                                  st.loadFutureDemoScenario();
                                  _toast('已载入「智慧园区三期」示范工程');
                                },
                                child: const Text('载入示范项目', style: TextStyle(fontSize: 11)),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: SketchColors.vision,
                                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                  minimumSize: const Size(0, 30),
                                ),
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute(builder: (_) => InspectionScreen(appState: st, initialTab: 2)),
                                ),
                                child: const Text('生成报告', style: TextStyle(fontSize: 11)),
                              ),
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                  minimumSize: const Size(0, 30),
                                ),
                                onPressed: _syncing ? null : _syncSnapshot,
                                child: const Text('同步大屏', style: TextStyle(fontSize: 11)),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (_syncing) ...[
                const SizedBox(height: 10),
                const SketchLoadingBanner(label: '正在同步快照至 Windows 电脑大屏...'),
              ],
              const SizedBox(height: 14),

              // 6 Compact Colored-Pencil KPI Cards
              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.55,
                children: [
                  _KpiTile(
                    title: '照片归档',
                    value: '${summary.photoCount} 张',
                    color: SketchColors.photo,
                    fill: SketchColors.photoSoft,
                    icon: Icons.photo_library_outlined,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PhotoModuleScreen(appState: st, initialTab: 1))),
                  ),
                  _KpiTile(
                    title: '图纸点位',
                    value: '${summary.pinCount} 个',
                    color: SketchColors.blueprint,
                    fill: SketchColors.blueprintSoft,
                    icon: Icons.map_outlined,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => BlueprintScreen(appState: st, initialTab: 0))),
                  ),
                  _KpiTile(
                    title: '验收通过率',
                    value: summary.checklistTotal == 0 ? '-' : '${(summary.checklistRate * 100).round()}%',
                    color: SketchColors.inspect,
                    fill: SketchColors.inspectSoft,
                    icon: Icons.fact_check_outlined,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => InspectionScreen(appState: st, initialTab: 0))),
                  ),
                  _KpiTile(
                    title: '未闭环隐患',
                    value: '${summary.openDefects} 项',
                    color: SketchColors.danger,
                    fill: SketchColors.dangerSoft,
                    icon: Icons.report_problem_outlined,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => InspectionScreen(appState: st, initialTab: 1))),
                  ),
                  _KpiTile(
                    title: '机柜负载',
                    value: '${summary.rackTotalU}U · ${summary.rackTotalWatts.toStringAsFixed(0)}W',
                    color: SketchColors.toolkit,
                    fill: SketchColors.toolkitSoft,
                    icon: Icons.dns_outlined,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => BlueprintScreen(appState: st, initialTab: 1))),
                  ),
                  _KpiTile(
                    title: '多版本文件',
                    value: '${summary.fileCount} 份',
                    color: SketchColors.files,
                    fill: SketchColors.filesSoft,
                    icon: Icons.account_tree_outlined,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => FilesScreen(appState: st))),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              SketchSectionTitle(title: '风险与缺漏雷达', color: SketchColors.danger),
              if (gaps.isEmpty)
                const SketchCard(
                  accentStripeColor: SketchColors.photo,
                  padding: EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Icon(Icons.verified_rounded, color: SketchColors.photo, size: 22),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text('未发现明显验收缺漏，可随时导出最终交付报告。', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                )
              else
                for (final (title, hint, color, onTap) in gaps)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: SketchCard(
                      accentStripeColor: color,
                      onTap: onTap,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          Icon(Icons.warning_amber_rounded, color: color, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                                Text(hint, style: const TextStyle(fontSize: 11, color: SketchColors.muted)),
                              ],
                            ),
                          ),
                          const Icon(Icons.chevron_right_rounded, color: SketchColors.muted),
                        ],
                      ),
                    ),
                  ),
              const SizedBox(height: 14),

              SketchSectionTitle(title: '照片标签归档分布', color: SketchColors.photo),
              SketchCard(
                accentStripeColor: SketchColors.photo,
                padding: const EdgeInsets.all(14),
                child: tagCounts.isEmpty
                    ? const Text('当前项目暂无归档照片', style: TextStyle(fontSize: 12.5, color: SketchColors.muted))
                    : Column(
                        children: [
                          for (final entry in tagCounts.entries)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 96,
                                    child: Text(
                                      entry.key,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(999),
                                      child: LinearProgressIndicator(
                                        value: entry.value / maxTag,
                                        minHeight: 10,
                                        backgroundColor: SketchColors.paper,
                                        valueColor: const AlwaysStoppedAnimation(SketchColors.photo),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    '${entry.value}',
                                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, fontFamily: 'monospace'),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _KpiTile extends StatelessWidget {
  final String title;
  final String value;
  final Color color;
  final Color fill;
  final IconData icon;
  final VoidCallback onTap;

  const _KpiTile({
    required this.title,
    required this.value,
    required this.color,
    required this.fill,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SketchCard(
      color: fill,
      borderColor: color,
      onTap: onTap,
      padding: const EdgeInsets.all(11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: color),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: SketchColors.muted),
                ),
              ),
            ],
          ),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, fontFamily: 'monospace', color: SketchColors.ink),
          ),
        ],
      ),
    );
  }
}
