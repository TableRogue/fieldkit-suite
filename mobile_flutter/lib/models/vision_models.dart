import 'package:flutter/material.dart';
import '../theme/sketch_theme.dart';

/// Spatial pin plotted on an offline architectural floor plan / blueprint.
class BlueprintPin {
  final String id;
  String project;
  double x; // normalized 0.0 .. 1.0
  double y; // normalized 0.0 .. 1.0
  String label;
  String category; // camera | ap | switch | access | fiber | defect
  String status; // planned | installed | verified | issue
  String ip;
  String? uplinkPinId;
  String note;
  List<String> linkedPhotoIds;
  String updatedAt;

  BlueprintPin({
    required this.id,
    required this.project,
    required this.x,
    required this.y,
    required this.label,
    this.category = 'camera',
    this.status = 'planned',
    this.ip = '',
    this.uplinkPinId,
    this.note = '',
    List<String>? linkedPhotoIds,
    required this.updatedAt,
  }) : linkedPhotoIds = linkedPhotoIds ?? [];

  static const List<String> allCategories = [
    'camera',
    'ap',
    'switch',
    'access',
    'fiber',
    'defect',
  ];

  static const List<String> allStatuses = [
    'planned',
    'installed',
    'verified',
    'issue',
  ];

  static String categoryLabel(String cat) {
    switch (cat) {
      case 'camera':
        return '监控球机/枪机';
      case 'ap':
        return '无线 AP';
      case 'switch':
        return '交换机';
      case 'access':
        return '门禁读卡';
      case 'fiber':
        return '光纤配线';
      case 'defect':
        return '现场隐患';
      default:
        return '点位';
    }
  }

  static String categoryShortLabel(String cat) {
    switch (cat) {
      case 'camera':
        return '监控';
      case 'ap':
        return 'AP';
      case 'switch':
        return '交换机';
      case 'access':
        return '门禁';
      case 'fiber':
        return '光纤';
      case 'defect':
        return '隐患';
      default:
        return '点位';
    }
  }

  static IconData categoryIcon(String cat) {
    switch (cat) {
      case 'camera':
        return Icons.videocam_outlined;
      case 'ap':
        return Icons.wifi_rounded;
      case 'switch':
        return Icons.hub_outlined;
      case 'access':
        return Icons.badge_outlined;
      case 'fiber':
        return Icons.cable_rounded;
      case 'defect':
        return Icons.report_problem_outlined;
      default:
        return Icons.place_outlined;
    }
  }

  static Color categoryColor(String cat) {
    switch (cat) {
      case 'camera':
        return SketchColors.photo;
      case 'ap':
        return SketchColors.lan;
      case 'switch':
        return SketchColors.blueprint;
      case 'access':
        return SketchColors.toolkit;
      case 'fiber':
        return SketchColors.inspect;
      case 'defect':
        return SketchColors.danger;
      default:
        return SketchColors.muted;
    }
  }

  static String statusLabel(String status) {
    switch (status) {
      case 'planned':
        return '待安装';
      case 'installed':
        return '已安装';
      case 'verified':
        return '已验收';
      case 'issue':
        return '异常';
      default:
        return status;
    }
  }

  static Color statusColor(String status) {
    switch (status) {
      case 'planned':
        return SketchColors.muted;
      case 'installed':
        return SketchColors.lan;
      case 'verified':
        return SketchColors.photo;
      case 'issue':
        return SketchColors.danger;
      default:
        return SketchColors.muted;
    }
  }

  BlueprintPin copyWith({
    String? project,
    double? x,
    double? y,
    String? label,
    String? category,
    String? status,
    String? ip,
    String? uplinkPinId,
    bool clearUplink = false,
    String? note,
    List<String>? linkedPhotoIds,
    String? updatedAt,
  }) =>
      BlueprintPin(
        id: id,
        project: project ?? this.project,
        x: x ?? this.x,
        y: y ?? this.y,
        label: label ?? this.label,
        category: category ?? this.category,
        status: status ?? this.status,
        ip: ip ?? this.ip,
        uplinkPinId: clearUplink ? null : (uplinkPinId ?? this.uplinkPinId),
        note: note ?? this.note,
        linkedPhotoIds: linkedPhotoIds != null ? List<String>.from(linkedPhotoIds) : List<String>.from(this.linkedPhotoIds),
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'project': project,
        'x': x,
        'y': y,
        'label': label,
        'category': category,
        'status': status,
        'ip': ip,
        if (uplinkPinId != null && uplinkPinId!.isNotEmpty) 'uplinkPinId': uplinkPinId,
        'note': note,
        if (linkedPhotoIds.isNotEmpty) 'linkedPhotoIds': linkedPhotoIds,
        'updatedAt': updatedAt,
      };

  factory BlueprintPin.fromJson(Map<String, dynamic> j) => BlueprintPin(
        id: j['id'].toString(),
        project: j['project']?.toString() ?? '',
        x: ((j['x'] as num?)?.toDouble() ?? 0.5).clamp(0.02, 0.98),
        y: ((j['y'] as num?)?.toDouble() ?? 0.5).clamp(0.02, 0.98),
        label: j['label']?.toString() ?? '未命名点位',
        category: j['category']?.toString() ?? 'camera',
        status: j['status']?.toString() ?? 'planned',
        ip: j['ip']?.toString() ?? '',
        uplinkPinId: j['uplinkPinId']?.toString(),
        note: j['note']?.toString() ?? '',
        linkedPhotoIds: (j['linkedPhotoIds'] as List?)?.map((e) => e.toString()).toList() ?? <String>[],
        updatedAt: j['updatedAt']?.toString() ?? '',
      );
}

/// Floor plan blueprint container isolated per project.
class ProjectBlueprint {
  String project;
  String templateType; // server_room | office_floor | campus_yard | custom_image
  String? customImagePath;
  String title;
  List<BlueprintPin> pins;

  ProjectBlueprint({
    required this.project,
    this.templateType = 'server_room',
    this.customImagePath,
    this.title = '核心机房平面图',
    List<BlueprintPin>? pins,
  }) : pins = pins ?? [];

  static String templateLabel(String type) {
    switch (type) {
      case 'server_room':
        return '核心机房平面图';
      case 'office_floor':
        return '办公标准层平面图';
      case 'campus_yard':
        return '园区周界平面图';
      case 'custom_image':
        return '自定义导入图纸';
      default:
        return '平面图';
    }
  }

  Map<String, dynamic> toJson() => {
        'project': project,
        'templateType': templateType,
        if (customImagePath != null) 'customImagePath': customImagePath,
        'title': title,
        'pins': pins.map((p) => p.toJson()).toList(),
      };

  factory ProjectBlueprint.fromJson(Map<String, dynamic> j) => ProjectBlueprint(
        project: j['project']?.toString() ?? '',
        templateType: j['templateType']?.toString() ?? 'server_room',
        customImagePath: j['customImagePath']?.toString(),
        title: j['title']?.toString() ?? templateLabel(j['templateType']?.toString() ?? 'server_room'),
        pins: (j['pins'] as List?)
                ?.whereType<Map>()
                .map((e) => BlueprintPin.fromJson(Map<String, dynamic>.from(e)))
                .toList() ??
            <BlueprintPin>[],
      );
}

/// Rack elevation equipment entry (1U .. 42U).
class RackUnit {
  final String id;
  String project;
  String rackName;
  int startU; // bottom U index (1-based)
  int heightU; // vertical span
  String name;
  String category; // switch | router | firewall | patch | odf | nvr | ups | server | cable_mgmt
  String ip;
  String vlan;
  double powerWatts;
  int portsUsed;
  int portsTotal;
  String status; // ok | warn | planned
  String note;

  RackUnit({
    required this.id,
    required this.project,
    this.rackName = 'A01 弱电总柜',
    required this.startU,
    this.heightU = 1,
    required this.name,
    this.category = 'switch',
    this.ip = '',
    this.vlan = '',
    this.powerWatts = 35,
    this.portsUsed = 0,
    this.portsTotal = 24,
    this.status = 'ok',
    this.note = '',
  });

  int get endU => startU + heightU - 1;

  bool overlaps(int otherStart, int otherHeight) {
    final otherEnd = otherStart + otherHeight - 1;
    return startU <= otherEnd && otherStart <= endU;
  }

  static const List<String> allCategories = [
    'switch',
    'router',
    'firewall',
    'patch',
    'odf',
    'nvr',
    'ups',
    'server',
    'cable_mgmt',
  ];

  static String categoryLabel(String cat) {
    switch (cat) {
      case 'switch':
        return '交换机';
      case 'router':
        return '路由器';
      case 'firewall':
        return '防火墙';
      case 'patch':
        return '配线架';
      case 'odf':
        return '光纤ODF';
      case 'nvr':
        return '录像机NVR';
      case 'ups':
        return 'UPS电源';
      case 'server':
        return '服务器';
      case 'cable_mgmt':
        return '理线器';
      default:
        return '设备';
    }
  }

  static Color categoryColor(String cat) {
    switch (cat) {
      case 'switch':
        return SketchColors.lan;
      case 'router':
        return SketchColors.blueprint;
      case 'firewall':
        return SketchColors.danger;
      case 'patch':
        return SketchColors.muted;
      case 'odf':
        return SketchColors.inspect;
      case 'nvr':
        return SketchColors.photo;
      case 'ups':
        return SketchColors.toolkit;
      case 'server':
        return SketchColors.vision;
      case 'cable_mgmt':
        return SketchColors.notes;
      default:
        return SketchColors.lan;
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'project': project,
        'rackName': rackName,
        'startU': startU,
        'heightU': heightU,
        'name': name,
        'category': category,
        'ip': ip,
        'vlan': vlan,
        'powerWatts': powerWatts,
        'portsUsed': portsUsed,
        'portsTotal': portsTotal,
        'status': status,
        'note': note,
      };

  factory RackUnit.fromJson(Map<String, dynamic> j) => RackUnit(
        id: j['id'].toString(),
        project: j['project']?.toString() ?? '',
        rackName: j['rackName']?.toString() ?? 'A01 弱电总柜',
        startU: ((j['startU'] as num?)?.toInt() ?? 1).clamp(1, 42),
        heightU: ((j['heightU'] as num?)?.toInt() ?? 1).clamp(1, 12),
        name: j['name']?.toString() ?? '未命名设备',
        category: j['category']?.toString() ?? 'switch',
        ip: j['ip']?.toString() ?? '',
        vlan: j['vlan']?.toString() ?? '',
        powerWatts: (j['powerWatts'] as num?)?.toDouble() ?? 0,
        portsUsed: (j['portsUsed'] as num?)?.toInt() ?? 0,
        portsTotal: (j['portsTotal'] as num?)?.toInt() ?? 24,
        status: j['status']?.toString() ?? 'ok',
        note: j['note']?.toString() ?? '',
      );
}

/// Engineering acceptance checklist item.
class InspectionItem {
  final String id;
  String project;
  String phase;
  String title;
  String standard;
  String status; // pending | pass | fail
  String remark;
  String updatedAt;

  InspectionItem({
    required this.id,
    required this.project,
    required this.phase,
    required this.title,
    this.standard = '',
    this.status = 'pending',
    this.remark = '',
    required this.updatedAt,
  });

  static String statusLabel(String status) {
    switch (status) {
      case 'pass':
        return '通过';
      case 'fail':
        return '异常';
      default:
        return '待检';
    }
  }

  static Color statusColor(String status) {
    switch (status) {
      case 'pass':
        return SketchColors.photo;
      case 'fail':
        return SketchColors.danger;
      default:
        return SketchColors.muted;
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'project': project,
        'phase': phase,
        'title': title,
        'standard': standard,
        'status': status,
        'remark': remark,
        'updatedAt': updatedAt,
      };

  factory InspectionItem.fromJson(Map<String, dynamic> j) => InspectionItem(
        id: j['id'].toString(),
        project: j['project']?.toString() ?? '',
        phase: j['phase']?.toString() ?? '通用检查',
        title: j['title']?.toString() ?? '',
        standard: j['standard']?.toString() ?? '',
        status: j['status']?.toString() ?? 'pending',
        remark: j['remark']?.toString() ?? '',
        updatedAt: j['updatedAt']?.toString() ?? '',
      );
}

/// Defect & rectification closed-loop ticket.
class DefectTicket {
  final String id;
  String project;
  String title;
  String locationTag;
  String severity; // high | medium | low
  String status; // open | in_progress | verified
  String assignee;
  String description;
  String resolution;
  String? linkedPinId;
  List<String> linkedPhotoIds;
  String createdAt;
  String updatedAt;

  DefectTicket({
    required this.id,
    required this.project,
    required this.title,
    this.locationTag = '',
    this.severity = 'medium',
    this.status = 'open',
    this.assignee = '',
    this.description = '',
    this.resolution = '',
    this.linkedPinId,
    List<String>? linkedPhotoIds,
    required this.createdAt,
    required this.updatedAt,
  }) : linkedPhotoIds = linkedPhotoIds ?? [];

  static String severityLabel(String severity) {
    switch (severity) {
      case 'high':
        return '紧急';
      case 'low':
        return '一般';
      default:
        return '重要';
    }
  }

  static Color severityColor(String severity) {
    switch (severity) {
      case 'high':
        return SketchColors.danger;
      case 'low':
        return SketchColors.lan;
      default:
        return SketchColors.warning;
    }
  }

  static String statusLabel(String status) {
    switch (status) {
      case 'open':
        return '待整改';
      case 'in_progress':
        return '整改中';
      case 'verified':
        return '已复验';
      default:
        return status;
    }
  }

  static Color statusColor(String status) {
    switch (status) {
      case 'open':
        return SketchColors.danger;
      case 'in_progress':
        return SketchColors.warning;
      case 'verified':
        return SketchColors.photo;
      default:
        return SketchColors.muted;
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'project': project,
        'title': title,
        'locationTag': locationTag,
        'severity': severity,
        'status': status,
        'assignee': assignee,
        'description': description,
        'resolution': resolution,
        if (linkedPinId != null && linkedPinId!.isNotEmpty) 'linkedPinId': linkedPinId,
        if (linkedPhotoIds.isNotEmpty) 'linkedPhotoIds': linkedPhotoIds,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  factory DefectTicket.fromJson(Map<String, dynamic> j) => DefectTicket(
        id: j['id'].toString(),
        project: j['project']?.toString() ?? '',
        title: j['title']?.toString() ?? '',
        locationTag: j['locationTag']?.toString() ?? '',
        severity: j['severity']?.toString() ?? 'medium',
        status: j['status']?.toString() ?? 'open',
        assignee: j['assignee']?.toString() ?? '',
        description: j['description']?.toString() ?? '',
        resolution: j['resolution']?.toString() ?? '',
        linkedPinId: j['linkedPinId']?.toString(),
        linkedPhotoIds: (j['linkedPhotoIds'] as List?)?.map((e) => e.toString()).toList() ?? <String>[],
        createdAt: j['createdAt']?.toString() ?? '',
        updatedAt: j['updatedAt']?.toString() ?? '',
      );
}

/// Vector handwritten acceptance signature stored with normalized coordinates (0..1).
class SignatureRecord {
  final String project;
  final String signerName;
  final String signerRole;
  final String signedAt;
  final List<List<List<double>>> strokes;

  SignatureRecord({
    required this.project,
    required this.signerName,
    required this.signerRole,
    required this.signedAt,
    required this.strokes,
  });

  /// Exports vector strokes into a clean inline SVG suitable for standalone HTML delivery reports.
  String toSvg({double width = 360, double height = 140}) {
    final buf = StringBuffer()
      ..write('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width.toStringAsFixed(0)} ${height.toStringAsFixed(0)}" ')
      ..write('width="${width.toStringAsFixed(0)}" height="${height.toStringAsFixed(0)}" ')
      ..write('style="background:#FFFDF8;border:1.4px solid #3F3932;border-radius:10px;">');
    // Subtle signature baseline
    final baseY = (height * 0.78).toStringAsFixed(1);
    buf.write('<line x1="20" y1="$baseY" x2="${(width - 20).toStringAsFixed(1)}" y2="$baseY" stroke="#E3DACB" stroke-dasharray="4 4" stroke-width="1.2"/>');
    for (final stroke in strokes) {
      if (stroke.length < 2) continue;
      final points = stroke.map((pt) {
        final px = (pt[0].clamp(0.0, 1.0) * width).toStringAsFixed(1);
        final py = (pt[1].clamp(0.0, 1.0) * height).toStringAsFixed(1);
        return '$px,$py';
      }).join(' ');
      buf.write('<polyline fill="none" stroke="#2B2723" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" points="$points"/>');
    }
    buf.write('</svg>');
    return buf.toString();
  }

  Map<String, dynamic> toJson() => {
        'project': project,
        'signerName': signerName,
        'signerRole': signerRole,
        'signedAt': signedAt,
        'strokes': strokes,
      };

  factory SignatureRecord.fromJson(Map<String, dynamic> j) {
    final parsedStrokes = <List<List<double>>>[];
    if (j['strokes'] is List) {
      for (final rawStroke in j['strokes'] as List) {
        if (rawStroke is! List) continue;
        final pts = <List<double>>[];
        for (final rawPt in rawStroke) {
          if (rawPt is List && rawPt.length >= 2) {
            pts.add([
              ((rawPt[0] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
              ((rawPt[1] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
            ]);
          }
        }
        if (pts.isNotEmpty) parsedStrokes.add(pts);
      }
    }
    return SignatureRecord(
      project: j['project']?.toString() ?? '',
      signerName: j['signerName']?.toString() ?? '',
      signerRole: j['signerRole']?.toString() ?? '甲方代表',
      signedAt: j['signedAt']?.toString() ?? '',
      strokes: parsedStrokes,
    );
  }
}

/// Aggregated readiness metrics for a project dashboard.
class ProjectHealthSummary {
  final int photoCount;
  final int pinCount;
  final int pinIssueCount;
  final int rackUnitsCount;
  final int rackTotalU;
  final double rackTotalWatts;
  final int checklistTotal;
  final int checklistPassed;
  final int checklistFailed;
  final int openDefects;
  final int highDefects;
  final int pendingTodos;
  final int fileCount;
  final bool signed;

  const ProjectHealthSummary({
    required this.photoCount,
    required this.pinCount,
    required this.pinIssueCount,
    required this.rackUnitsCount,
    required this.rackTotalU,
    required this.rackTotalWatts,
    required this.checklistTotal,
    required this.checklistPassed,
    required this.checklistFailed,
    required this.openDefects,
    required this.highDefects,
    required this.pendingTodos,
    required this.fileCount,
    required this.signed,
  });

  double get checklistRate => checklistTotal == 0 ? 0.0 : checklistPassed / checklistTotal;

  /// Composite readiness score (0.0 .. 1.0) combining archive, blueprint, checklist, defects, and signature.
  double get readinessScore {
    double score = 0.0;
    // Photos (20%): 4+ photos earns full credit
    score += 0.20 * (photoCount / 4.0).clamp(0.0, 1.0);
    // Blueprint pins (15%): 3+ pins earns full credit
    score += 0.15 * (pinCount / 3.0).clamp(0.0, 1.0);
    // Checklist pass rate (35%)
    score += 0.35 * checklistRate;
    // Defect closure & risk penalty (15%): starts full when no open defects
    final defectFactor = openDefects == 0 ? 1.0 : (1.0 - (openDefects * 0.22 + highDefects * 0.15)).clamp(0.0, 1.0);
    score += 0.15 * defectFactor;
    // Files & signature (15%): 5% for managed files, 10% for handover signature
    if (fileCount > 0) score += 0.05;
    if (signed) score += 0.10;
    return score.clamp(0.0, 1.0);
  }
}
