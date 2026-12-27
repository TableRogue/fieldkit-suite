import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/vision_models.dart';
import '../state/app_state.dart';

/// Generates standalone Markdown and printable Warm-Sketchbook HTML project delivery reports.
class ReportGeneratorService {
  ReportGeneratorService._();

  static String _esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String generateDeliveryMarkdown(AppState state, {String? projectName}) {
    final proj = projectName ?? state.activeProject;
    final summary = state.projectHealthSummary(proj);
    final photos = state.photosForProject(proj);
    final bp = state.blueprintForProject(proj);
    final racks = state.rackUnitsForProject(proj);
    final checks = state.inspectionForProject(proj);
    final defects = state.defectsForProject(proj);
    final sig = state.signatureForProject(proj);
    final projNotes = state.notes.where((n) => n.project.isEmpty || n.project == proj).toList();
    final now = DateTime.now();
    final stamp =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    final buf = StringBuffer();
    buf.writeln('# 小华实施 · 项目交付验收报告');
    buf.writeln();
    buf.writeln('- **项目名称**：$proj');
    buf.writeln('- **报告时间**：$stamp');
    buf.writeln('- **生成终端**：${state.deviceName} (v${AppState.appVersion})');
    buf.writeln('- **综合就绪度**：${(summary.readinessScore * 100).round()}%');
    buf.writeln();
    buf.writeln('## 一、核心交付指标');
    buf.writeln();
    buf.writeln('| 指标 | 数值 |');
    buf.writeln('| --- | --- |');
    buf.writeln('| 归档照片 | ${summary.photoCount} 张 |');
    buf.writeln('| 图纸点位 | ${summary.pinCount} 个（异常 ${summary.pinIssueCount}） |');
    buf.writeln('| 机柜设备 | ${summary.rackUnitsCount} 台 / ${summary.rackTotalU}U / ${summary.rackTotalWatts.toStringAsFixed(0)}W |');
    buf.writeln('| 验收项通过 | ${summary.checklistPassed} / ${summary.checklistTotal}（异常 ${summary.checklistFailed}） |');
    buf.writeln('| 未闭环隐患 | ${summary.openDefects} 项（紧急 ${summary.highDefects}） |');
    buf.writeln('| 受控版本文件 | ${summary.fileCount} 份 |');
    buf.writeln('| 签收状态 | ${sig != null ? "已签收（${sig.signerName} · ${sig.signerRole}）" : "待签收"} |');
    buf.writeln();

    buf.writeln('## 二、归档照片标签分布');
    buf.writeln();
    if (photos.isEmpty) {
      buf.writeln('> 暂无归档照片。');
    } else {
      final counts = <String, int>{};
      for (final p in photos) {
        final key = p.nonEmptyTags.isNotEmpty ? p.nonEmptyTags.first : '未分类';
        counts[key] = (counts[key] ?? 0) + 1;
      }
      for (final entry in counts.entries) {
        buf.writeln('- **${entry.key}**：${entry.value} 张');
      }
    }
    buf.writeln();

    buf.writeln('## 三、图纸点位清单（${bp.title}）');
    buf.writeln();
    if (bp.pins.isEmpty) {
      buf.writeln('> 暂未标注图纸点位。');
    } else {
      buf.writeln('| 点位名称 | 类型 | IP 地址 | 状态 | 备注 |');
      buf.writeln('| --- | --- | --- | --- | --- |');
      for (final p in bp.pins) {
        buf.writeln(
          '| ${p.label} | ${BlueprintPin.categoryShortLabel(p.category)} | ${p.ip.isEmpty ? "-" : p.ip} | ${BlueprintPin.statusLabel(p.status)} | ${p.note} |',
        );
      }
    }
    buf.writeln();

    buf.writeln('## 四、机柜 U 位明细');
    buf.writeln();
    if (racks.isEmpty) {
      buf.writeln('> 暂无上架机柜设备。');
    } else {
      buf.writeln('| U 位 | 设备名称 | 类别 | 管理 IP / VLAN | 功耗 | 端口占用 |');
      buf.writeln('| --- | --- | --- | --- | --- | --- |');
      for (final r in racks) {
        final uSpan = r.heightU > 1 ? '${r.startU}U-${r.endU}U' : '${r.startU}U';
        buf.writeln(
          '| $uSpan | ${r.name} | ${RackUnit.categoryLabel(r.category)} | ${r.ip} ${r.vlan} | ${r.powerWatts.toStringAsFixed(0)}W | ${r.portsUsed}/${r.portsTotal} |',
        );
      }
    }
    buf.writeln();

    buf.writeln('## 五、验收检查项');
    buf.writeln();
    if (checks.isEmpty) {
      buf.writeln('> 暂无验收检查项。');
    } else {
      buf.writeln('| 阶段 | 检查项 | 验收标准/实测 | 结果 |');
      buf.writeln('| --- | --- | --- | --- |');
      for (final c in checks) {
        buf.writeln('| ${c.phase} | ${c.title} | ${c.standard} | ${InspectionItem.statusLabel(c.status)} |');
      }
    }
    buf.writeln();

    buf.writeln('## 六、隐患整改闭环');
    buf.writeln();
    if (defects.isEmpty) {
      buf.writeln('> 暂无隐患整改单。');
    } else {
      buf.writeln('| 标题 | 级别 | 责任人 | 状态 | 位置/说明 |');
      buf.writeln('| --- | --- | --- | --- | --- |');
      for (final d in defects) {
        buf.writeln(
          '| ${d.title} | ${DefectTicket.severityLabel(d.severity)} | ${d.assignee} | ${DefectTicket.statusLabel(d.status)} | ${d.locationTag} ${d.resolution} |',
        );
      }
    }
    buf.writeln();

    if (projNotes.isNotEmpty) {
      buf.writeln('## 七、现场重要纪要');
      buf.writeln();
      for (final n in projNotes.take(8)) {
        final prefix = n.isTodo ? (n.done ? '[x] ' : '[ ] ') : '';
        buf.writeln('- **$prefix${n.title}**：${n.body.replaceAll('\n', ' / ')}');
      }
      buf.writeln();
    }

    buf.writeln('## 八、验收签收');
    buf.writeln();
    if (sig != null) {
      buf.writeln('- 签收人：**${sig.signerName}**（${sig.signerRole}）');
      buf.writeln('- 签收时间：${sig.signedAt}');
    } else {
      buf.writeln('> 尚未采集现场电子签名。');
    }
    return buf.toString();
  }

  static String generateDeliveryHtml(AppState state, {String? projectName}) {
    final proj = projectName ?? state.activeProject;
    final summary = state.projectHealthSummary(proj);
    final photos = state.photosForProject(proj);
    final bp = state.blueprintForProject(proj);
    final racks = state.rackUnitsForProject(proj);
    final checks = state.inspectionForProject(proj);
    final defects = state.defectsForProject(proj);
    final sig = state.signatureForProject(proj);
    final projNotes = state.notes.where((n) => n.project.isEmpty || n.project == proj).toList();
    final now = DateTime.now();
    final stamp =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    final tagDist = <String, int>{};
    for (final p in photos) {
      final key = p.nonEmptyTags.isNotEmpty ? p.nonEmptyTags.first : '未分类';
      tagDist[key] = (tagDist[key] ?? 0) + 1;
    }

    final maxTagCount = tagDist.values.fold<int>(1, (m, v) => v > m ? v : m);
    final tagBarsHtml = tagDist.isEmpty
        ? '<p class="muted">暂无归档照片记录。</p>'
        : tagDist.entries.map((e) {
            final pct = ((e.value / maxTagCount) * 100).round();
            return '<div class="bar-row"><span class="bar-label">${_esc(e.key)}</span><div class="bar-track"><div class="bar-fill" style="width:$pct%"></div></div><span class="bar-val">${e.value} 张</span></div>';
          }).join();

    final pinsRows = bp.pins.isEmpty
        ? '<tr><td colspan="5" class="muted">暂未标注点位</td></tr>'
        : bp.pins
            .map((p) =>
                '<tr><td><strong>${_esc(p.label)}</strong></td><td>${_esc(BlueprintPin.categoryShortLabel(p.category))}</td><td><code>${_esc(p.ip.isEmpty ? "-" : p.ip)}</code></td><td><span class="badge">${_esc(BlueprintPin.statusLabel(p.status))}</span></td><td>${_esc(p.note)}</td></tr>')
            .join();

    final rackRows = racks.isEmpty
        ? '<tr><td colspan="6" class="muted">暂未上架设备</td></tr>'
        : racks.map((r) {
            final uSpan = r.heightU > 1 ? '${r.startU}U-${r.endU}U' : '${r.startU}U';
            return '<tr><td><code>$uSpan</code></td><td><strong>${_esc(r.name)}</strong></td><td>${_esc(RackUnit.categoryLabel(r.category))}</td><td><code>${_esc(r.ip)}</code> ${_esc(r.vlan)}</td><td>${r.powerWatts.toStringAsFixed(0)}W</td><td>${r.portsUsed}/${r.portsTotal}</td></tr>';
          }).join();

    final checkRows = checks.isEmpty
        ? '<tr><td colspan="4" class="muted">暂无验收项</td></tr>'
        : checks.map((c) {
            final cls = c.status == 'pass' ? 'ok' : (c.status == 'fail' ? 'err' : '');
            return '<tr><td>${_esc(c.phase)}</td><td><strong>${_esc(c.title)}</strong></td><td>${_esc(c.standard)}</td><td><span class="badge $cls">${_esc(InspectionItem.statusLabel(c.status))}</span></td></tr>';
          }).join();

    final defectRows = defects.isEmpty
        ? '<tr><td colspan="5" class="muted">暂无整改单</td></tr>'
        : defects.map((d) {
            final cls = d.status == 'verified' ? 'ok' : (d.severity == 'high' ? 'err' : 'warn');
            return '<tr><td><strong>${_esc(d.title)}</strong></td><td><span class="badge $cls">${_esc(DefectTicket.severityLabel(d.severity))}</span></td><td>${_esc(d.assignee)}</td><td>${_esc(DefectTicket.statusLabel(d.status))}</td><td>${_esc(d.locationTag)} ${_esc(d.resolution)}</td></tr>';
          }).join();

    final notesHtml = projNotes.isEmpty
        ? '<p class="muted">暂无现场纪要。</p>'
        : '<ul>${projNotes.take(8).map((n) => '<li><strong>${_esc(n.title)}</strong>：${_esc(n.body.replaceAll('\n', ' / '))}</li>').join()}</ul>';

    final sigHtml = sig == null
        ? '<p class="muted">尚未采集现场手写签收。</p>'
        : '<div class="sig-box">${sig.toSvg()}<div><p><strong>签收人：</strong>${_esc(sig.signerName)}（${_esc(sig.signerRole)}）</p><p class="muted">签收时间：${_esc(sig.signedAt)}</p></div></div>';

    return '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>小华实施 · ${_esc(proj)} 交付验收报告</title>
  <style>
    :root { --paper:#FAF6EE; --surface:#FFFDF8; --ink:#2B2723; --muted:#665E54; --stroke:#3F3932; --line:#E3DACB; --lan:#3B6EA5; --photo:#4E8C6F; --notes:#D97E3A; --danger:#C44742; --inspect:#2F8F83; }
    * { box-sizing:border-box; }
    body { margin:0; padding:28px 18px 48px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif; color:var(--ink); background-color:var(--paper); background-image:repeating-linear-gradient(0deg,transparent,transparent 27px,rgba(166,138,100,0.12) 27px,rgba(166,138,100,0.12) 28px); }
    .doc { max-width:960px; margin:0 auto; display:flex; flex-direction:column; gap:18px; }
    .card { background:var(--surface); border:1.8px solid var(--stroke); border-radius:16px; box-shadow:3px 3px 0 rgba(166,138,100,0.18); padding:18px 20px; }
    .hero { border-top:6px solid var(--lan); display:flex; justify-content:space-between; align-items:center; flex-wrap:wrap; gap:14px; }
    .kicker { font-size:12px; font-weight:700; color:var(--lan); letter-spacing:0.04em; }
    h1 { margin:4px 0 6px; font-size:24px; }
    h2 { margin:0 0 12px; font-size:16px; border-left:4px solid var(--inspect); padding-left:10px; }
    .meta { font-size:12.5px; color:var(--muted); }
    .score { min-width:116px; text-align:center; background:#E4F4F1; border:1.6px solid var(--inspect); border-radius:14px; padding:10px 14px; }
    .score strong { display:block; font-size:28px; font-family:ui-monospace,monospace; color:var(--inspect); }
    .kpi-grid { display:grid; grid-template-columns:repeat(auto-fit,minmax(135px,1fr)); gap:12px; }
    .kpi { background:var(--paper); border:1.3px solid var(--line); border-radius:12px; padding:12px; }
    .kpi span { font-size:11.5px; color:var(--muted); }
    .kpi strong { display:block; font-size:20px; margin-top:4px; font-family:ui-monospace,monospace; }
    table { width:100%; border-collapse:collapse; font-size:12.5px; }
    th, td { text-align:left; padding:8px 10px; border-bottom:1px solid var(--line); vertical-align:top; }
    th { background:var(--paper); color:var(--muted); font-weight:700; }
    code { background:var(--paper); border:1px solid var(--line); padding:1px 6px; border-radius:5px; font-size:11.5px; }
    .badge { display:inline-block; padding:2px 8px; border-radius:999px; font-size:11px; font-weight:700; border:1px solid var(--line); background:var(--paper); }
    .badge.ok { background:#E5F2EA; color:var(--photo); border-color:var(--photo); }
    .badge.warn { background:#FBF0E4; color:var(--notes); border-color:var(--notes); }
    .badge.err { background:#FCE8E7; color:var(--danger); border-color:var(--danger); }
    .bar-row { display:flex; align-items:center; gap:10px; margin:8px 0; font-size:12.5px; }
    .bar-label { width:120px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .bar-track { flex:1; height:12px; background:var(--paper); border:1px solid var(--line); border-radius:999px; overflow:hidden; }
    .bar-fill { height:100%; background:linear-gradient(90deg,var(--photo),var(--lan)); }
    .bar-val { width:56px; text-align:right; font-family:ui-monospace,monospace; color:var(--muted); }
    .sig-box { display:flex; align-items:center; flex-wrap:wrap; gap:16px; }
    .muted { color:var(--muted); font-size:12.5px; }
    @media print { body { background:#fff; } .card { box-shadow:none; break-inside:avoid; } }
  </style>
</head>
<body>
  <div class="doc">
    <section class="card hero">
      <div>
        <div class="kicker">小华实施 · 暖米素描本交付工坊 (v${_esc(AppState.appVersion)})</div>
        <h1>${_esc(proj)}</h1>
        <div class="meta">报告生成时间：${_esc(stamp)} · 生成终端：${_esc(state.deviceName)} · 离线单文件可归档打印</div>
      </div>
      <div class="score">
        <strong>${(summary.readinessScore * 100).round()}%</strong>
        <span class="meta">综合就绪度</span>
      </div>
    </section>

    <section class="card">
      <h2>核心交付指标</h2>
      <div class="kpi-grid">
        <div class="kpi"><span>归档照片</span><strong>${summary.photoCount}</strong></div>
        <div class="kpi"><span>图纸点位</span><strong>${summary.pinCount}</strong></div>
        <div class="kpi"><span>机柜占用</span><strong>${summary.rackTotalU}U</strong></div>
        <div class="kpi"><span>机柜功耗</span><strong>${summary.rackTotalWatts.toStringAsFixed(0)}W</strong></div>
        <div class="kpi"><span>验收通过</span><strong>${summary.checklistPassed}/${summary.checklistTotal}</strong></div>
        <div class="kpi"><span>未闭环隐患</span><strong>${summary.openDefects}</strong></div>
      </div>
    </section>

    <section class="card">
      <h2>归档照片标签分布</h2>
      $tagBarsHtml
    </section>

    <section class="card">
      <h2>图纸点位清单（${_esc(bp.title)}）</h2>
      <table>
        <thead><tr><th>点位名称</th><th>类型</th><th>IP 地址</th><th>状态</th><th>备注</th></tr></thead>
        <tbody>$pinsRows</tbody>
      </table>
    </section>

    <section class="card">
      <h2>机柜 U 位明细</h2>
      <table>
        <thead><tr><th>U 位</th><th>设备名称</th><th>类别</th><th>管理 IP / VLAN</th><th>功耗</th><th>端口</th></tr></thead>
        <tbody>$rackRows</tbody>
      </table>
    </section>

    <section class="card">
      <h2>验收检查项</h2>
      <table>
        <thead><tr><th>阶段</th><th>检查项</th><th>验收标准 / 实测</th><th>结果</th></tr></thead>
        <tbody>$checkRows</tbody>
      </table>
    </section>

    <section class="card">
      <h2>隐患整改闭环</h2>
      <table>
        <thead><tr><th>标题</th><th>级别</th><th>责任人</th><th>状态</th><th>位置 / 整改结果</th></tr></thead>
        <tbody>$defectRows</tbody>
      </table>
    </section>

    <section class="card">
      <h2>现场纪要</h2>
      $notesHtml
    </section>

    <section class="card">
      <h2>现场电子签收</h2>
      $sigHtml
    </section>
  </div>
</body>
</html>''';
  }

  static Future<File> saveReportToDocuments({
    required String content,
    required String projectName,
    required String extension,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeProject = projectName
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_')
        .replaceAll(RegExp(r'\s+'), '_');
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    final ext = extension.replaceFirst('.', '');
    final file = File('${dir.path}/${safeProject}_交付验收报告_$stamp.$ext');
    await file.writeAsString(content, flush: true);
    return file;
  }
}
