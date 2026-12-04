import '../../navigation/content_navigation.dart';
import '../../services/permission_service.dart';
import '../../verticals/oil_change/services/wa_campaign_service.dart';
import '../assistant_tool.dart';
import '../assistant_tool_result.dart';
import '../exec/assistant_actions.dart';

/// الرسائل الجماعية من المساعد (ج6).
///
/// القراءة: الحالة والعدد والكلفة. الكتابة بطاقة تأكيد فقط: لا رسالة تُرسل
/// ولا قالب يُرفع ولا حملة تُلغى قبل ضغطة صاحب المحل على زر البطاقة.
/// كل القواعد (الرقم الخاص، القالب المعتمد، الرصيد، حملة واحدة) يعيد فحصها الخادم.
List<AssistantTool> buildWaCampaignTools({
  required bool Function(String routeId) canOpen,
  WaCampaignBackend backend = const ServiceWaCampaignBackend(),
}) => [
  CampaignStatusTool(backend),
  CampaignAudienceTool(backend),
  ProposeCampaignTool(backend, canOpen),
  ProposeCampaignControlTool(backend, canOpen),
  ProposeCampaignTemplateTool(backend, canOpen),
];

const waCampaignToolNames = {
  'campaign_status',
  'campaign_audience',
  'propose_campaign',
  'propose_campaign_control',
  'propose_campaign_template',
};

/// ما تحتاجه الأدوات من الخدمة، ليُختبر بلا خادم.
abstract class WaCampaignBackend {
  const WaCampaignBackend();
  Future<List<WaCampaignTemplate>> templates();
  Future<List<WaReadyTemplate>> readyCatalog();
  Future<List<WaCampaign>> campaigns();
  Future<WaAudiencePreview> preview(WaAudienceFilter f, {int limit = 3});
  Future<List<({String car, int count})>> carList();
  Future<Map<String, dynamic>> create({
    required String templateId,
    required WaAudienceFilter filter,
    String? offer,
    String? title,
  });
  Future<Map<String, dynamic>> cancel(String id);
  Future<Map<String, dynamic>> resume(String id);
  Future<({bool ok, String? templateId, String? messageAr})> useReady(String key);
  Future<({bool ok, String? templateId, String? messageAr})> saveAndSubmit({
    required String title,
    required String body,
  });
}

class ServiceWaCampaignBackend extends WaCampaignBackend {
  const ServiceWaCampaignBackend();
  WaCampaignService get _s => WaCampaignService.instance;
  @override
  Future<List<WaCampaignTemplate>> templates() => _s.templates();
  @override
  Future<List<WaReadyTemplate>> readyCatalog() => _s.readyCatalog();
  @override
  Future<List<WaCampaign>> campaigns() => _s.campaigns(limit: 5);
  @override
  Future<WaAudiencePreview> preview(WaAudienceFilter f, {int limit = 3}) =>
      _s.preview(f, limit: limit);
  @override
  Future<List<({String car, int count})>> carList() => _s.carList();
  @override
  Future<Map<String, dynamic>> create({
    required String templateId,
    required WaAudienceFilter filter,
    String? offer,
    String? title,
  }) => _s.create(templateId: templateId, filter: filter, offer: offer, title: title);
  @override
  Future<Map<String, dynamic>> cancel(String id) => _s.cancel(id);
  @override
  Future<Map<String, dynamic>> resume(String id) => _s.resume(id);
  @override
  Future<({bool ok, String? templateId, String? messageAr})> useReady(String key) =>
      _s.useReady(key);
  @override
  Future<({bool ok, String? templateId, String? messageAr})> saveAndSubmit({
    required String title,
    required String body,
  }) => _s.saveAndSubmit(title: title, body: body);
}

String _norm(String s) => s
    .trim()
    .toLowerCase()
    .replaceAll(RegExp('[أإآ]'), 'ا')
    .replaceAll('ة', 'ه')
    .replaceAll('ى', 'ي')
    .replaceAll(RegExp(r'\s+'), ' ');

String? _str(Object? v) {
  final t = v?.toString().trim();
  return t == null || t.isEmpty ? null : t;
}

/// اختيار الزبائن من معطيات النموذج: غياب بالأيام و/أو سيارات.
WaAudienceFilter _filterFrom(Map<String, Object?> args) {
  final days = (args['absent_days'] as num?)?.toInt();
  final cars = [
    for (final c in (args['cars'] as List? ?? const []))
      if (_str(c) != null) _str(c)!,
  ];
  return WaAudienceFilter(
    absentDays: days != null && days > 0 ? days : null,
    cars: cars,
  );
}

/// السيارات كما قالها المستخدم ← أسماؤها في سجل المحل (تطابق تقريبي).
Future<({List<String> matched, List<String> missing})> _matchCars(
  WaCampaignBackend b,
  List<String> asked,
) async {
  if (asked.isEmpty) return (matched: const <String>[], missing: const <String>[]);
  final list = await b.carList();
  final matched = <String>[];
  final missing = <String>[];
  for (final a in asked) {
    final na = _norm(a);
    final hits = [
      for (final c in list)
        if (_norm(c.car) == na || _norm(c.car).contains(na) || na.contains(_norm(c.car))) c.car,
    ];
    if (hits.isEmpty) {
      missing.add(a);
    } else {
      matched.addAll(hits);
    }
  }
  return (matched: matched.toSet().toList(), missing: missing);
}

const _perm = [PermissionKeys.settingsApp];

const _argsAudience = {
  'absent_days': AssistantArgSpec(AssistantArgType.integer),
  'cars': AssistantArgSpec(AssistantArgType.list),
};

// ── القراءة ──────────────────────────────────────────────────────────────────

class CampaignStatusTool extends AssistantTool {
  const CampaignStatusTool(this.b);
  final WaCampaignBackend b;

  @override
  String get name => 'campaign_status';
  @override
  List<String> get requiredPermissions => _perm;

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    try {
      final all = await Future.wait<Object>([
        b.preview(const WaAudienceFilter(), limit: 1),
        b.campaigns(),
        b.templates(),
        b.readyCatalog(),
      ]);
      final p = all[0] as WaAudiencePreview;
      final camps = all[1] as List<WaCampaign>;
      final tpls = all[2] as List<WaCampaignTemplate>;
      final ready = all[3] as List<WaReadyTemplate>;
      final used = {for (final t in tpls) t.readyKey};
      Map<String, Object?> c(WaCampaign x) => {
        'title': x.titleAr,
        'status': x.statusAr,
        'total': x.total,
        'sent': x.sent,
        'failed': x.failed,
        'not_sent': x.skipped,
        'remaining': x.remaining,
        'pause_reason': ?x.pauseReasonAr,
      };
      final open = camps.where((x) => x.open).firstOrNull;
      return AssistantToolResult.success(name, [
        {
          'allowed': p.allowed,
          if (!p.allowed) 'not_allowed_reason': p.reason == 'shared_number' ? 'يحتاج رقم واتساب خاص بالمحل' : 'واتساب غير مربوط',
          // الخادم لا يحسب العدد والرصيد لمحل غير مسموح له، فلا نذكر أصفاراً.
          if (p.allowed) 'customers_with_whatsapp': p.count,
          if (p.allowed) 'balance_messages': p.balance,
          'units_per_customer': 2,
          'open_campaign': ?(open == null ? null : c(open)),
          'recent': [for (final x in camps.where((x) => !x.open).take(3)) c(x)],
          'approved_templates': [for (final t in tpls.where((t) => t.approved)) t.titleAr],
          'pending_templates': [for (final t in tpls.where((t) => t.pending)) t.titleAr],
          'rejected_templates': [for (final t in tpls.where((t) => t.status == 'rejected')) t.titleAr],
          'ready_templates': [for (final r in ready.where((r) => !used.contains(r.key))) r.titleAr],
        },
      ], source: 'من شاشة الرسائل الجماعية');
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

class CampaignAudienceTool extends AssistantTool {
  const CampaignAudienceTool(this.b);
  final WaCampaignBackend b;

  @override
  String get name => 'campaign_audience';
  @override
  List<String> get requiredPermissions => _perm;
  @override
  Map<String, AssistantArgSpec> get args => const {
    ..._argsAudience,
    'list_cars': AssistantArgSpec(AssistantArgType.boolean),
  };

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    try {
      if (args['list_cars'] == true) {
        final cars = await b.carList();
        return AssistantToolResult.success(name, [
          for (final c in cars.take(40)) {'car': c.car, 'customers': c.count},
        ], source: 'من شاشة الرسائل الجماعية');
      }
      var f = _filterFrom(args);
      final m = await _matchCars(b, f.cars);
      if (f.cars.isNotEmpty && m.matched.isEmpty) {
        return AssistantToolResult.success(name, [
          {'no_car_match': true, 'cars': f.cars},
        ]);
      }
      f = WaAudienceFilter(absentDays: f.absentDays, cars: m.matched);
      final p = await b.preview(f, limit: 1);
      return AssistantToolResult.success(name, [
        {
          'who': f.labelAr,
          'customers': p.count,
          'messages_needed': p.unitsNeeded,
          'balance_messages': p.balance,
          'enough_balance': p.enoughBalance,
          'allowed': p.allowed,
          if (m.missing.isNotEmpty) 'cars_not_found': m.missing,
        },
      ], source: 'من شاشة الرسائل الجماعية');
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

// ── بطاقات التأكيد ────────────────────────────────────────────────────────────

abstract class _CampaignExec extends AssistantTool {
  const _CampaignExec(this.b, this.canOpen);
  final WaCampaignBackend b;
  final bool Function(String routeId) canOpen;

  @override
  List<String> get requiredPermissions => _perm;

  AssistantToolResult? denied() => canOpen(AppContentRoutes.oilWhatsappCampaigns)
      ? null
      : AssistantToolResult.failure(name, 'forbidden', needs: PermissionKeys.settingsApp);
}

/// «ابعث عرض لكل الزبائن»: بطاقة بالقالب والعدد والكلفة والرسالة كما تصل.
class ProposeCampaignTool extends _CampaignExec {
  const ProposeCampaignTool(super.b, super.canOpen);

  @override
  String get name => 'propose_campaign';
  @override
  Map<String, AssistantArgSpec> get args => const {
    'template': AssistantArgSpec(AssistantArgType.string),
    'offer': AssistantArgSpec(AssistantArgType.string),
    ..._argsAudience,
  };

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    final no = denied();
    if (no != null) return no;
    try {
      final tpls = await b.templates();
      final camps = await b.campaigns();
      final open = camps.where((x) => x.open).firstOrNull;
      if (open != null) {
        return AssistantToolResult.success(name, [
          {'campaign_running': true, 'title': open.titleAr, 'sent': open.sent, 'total': open.total, 'status': open.statusAr},
        ]);
      }
      final approved = tpls.where((t) => t.approved).toList();
      if (approved.isEmpty) {
        final ready = await b.readyCatalog();
        return AssistantToolResult.success(name, [
          {
            'no_approved_template': true,
            'pending_templates': [for (final t in tpls.where((t) => t.pending)) t.titleAr],
            'ready_templates': [for (final r in ready) r.titleAr],
          },
        ]);
      }
      final want = _str(args['template']);
      WaCampaignTemplate? tpl;
      if (want != null) {
        final nw = _norm(want);
        final hits = [
          for (final t in approved)
            if (_norm(t.titleAr) == nw || _norm(t.titleAr).contains(nw) || nw.contains(_norm(t.titleAr))) t,
        ];
        tpl = hits.length == 1 ? hits.first : null;
      } else if (approved.length == 1) {
        tpl = approved.first;
      }
      if (tpl == null) {
        final labels = [for (final t in approved) t.titleAr];
        return AssistantToolResult.success(
          name,
          [{'ask_template': true, 'choices': labels}],
          extra: {
            'ambiguous': true,
            'candidates': [for (final l in labels.take(8)) {'label': l}],
            'candidates_total': labels.length,
          },
        );
      }
      final offer = _str(args['offer']);
      if (tpl.needsOffer && offer == null) {
        return AssistantToolResult.success(name, [
          {'ask_offer': true, 'template': tpl.titleAr},
        ]);
      }
      var f = _filterFrom(args);
      final m = await _matchCars(b, f.cars);
      if (f.cars.isNotEmpty && m.matched.isEmpty) {
        return AssistantToolResult.success(name, [
          {'no_car_match': true, 'cars': f.cars},
        ]);
      }
      f = WaAudienceFilter(absentDays: f.absentDays, cars: m.matched);
      final p = await b.preview(f, limit: 1);
      if (!p.allowed) {
        return AssistantToolResult.success(name, [
          {'not_allowed': true, 'reason': p.reason == 'shared_number' ? 'يحتاج رقم واتساب خاص بالمحل' : 'واتساب غير مربوط'},
        ]);
      }
      if (p.count == 0) {
        return AssistantToolResult.success(name, [
          {'no_recipients': true, 'who': f.labelAr},
        ]);
      }
      if (!p.enoughBalance) {
        return AssistantToolResult.success(name, [
          {'insufficient_balance': true, 'customers': p.count, 'messages_needed': p.unitsNeeded, 'balance_messages': p.balance},
        ]);
      }
      final first = p.rows.firstOrNull;
      final sample = '${waCampaignRender(tpl.bodyAr, customer: first?.name, car: first?.car, offer: offer)}\n\n$waCampaignFooterAr';
      final chosen = tpl;
      final actionId = AssistantActions.register((_) async {
        final res = await b.create(
          templateId: chosen.id,
          filter: f,
          offer: chosen.needsOffer ? offer : null,
          title: chosen.titleAr,
        );
        if (res['ok'] == true) return null;
        return waCampaignCreateErrorAr(res['error'] as String?, res);
      }, label: 'رسالة جماعية');
      final row = {
        'template': tpl.titleAr,
        'who': f.labelAr,
        'customers': p.count,
        'messages_needed': p.unitsNeeded,
        'balance_messages': p.balance,
        'offer': ?(tpl.needsOffer ? offer : null),
        'sample': sample,
        if (m.missing.isNotEmpty) 'cars_not_found': m.missing,
        'awaiting_confirm': true,
      };
      return AssistantToolResult.success(name, [row], extra: {'action_id': actionId, ...row});
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

/// إلغاء الباقي أو إكمال حملة متوقفة.
class ProposeCampaignControlTool extends _CampaignExec {
  const ProposeCampaignControlTool(super.b, super.canOpen);

  @override
  String get name => 'propose_campaign_control';
  @override
  Map<String, AssistantArgSpec> get args => const {
    'action': AssistantArgSpec(AssistantArgType.string, required: true, allowed: {'cancel', 'resume'}),
  };

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    final no = denied();
    if (no != null) return no;
    final action = '${args['action']}';
    try {
      final open = (await b.campaigns()).where((x) => x.open).firstOrNull;
      if (open == null) {
        return AssistantToolResult.success(name, [{'no_open_campaign': true}]);
      }
      if (action == 'resume' && !open.paused) {
        return AssistantToolResult.success(name, [
          {'not_paused': true, 'status': open.statusAr},
        ]);
      }
      final actionId = AssistantActions.register((_) async {
        final res = action == 'cancel' ? await b.cancel(open.id) : await b.resume(open.id);
        return res['ok'] == true ? null : 'تغيّرت حالتها. افتح الرسائل الجماعية.';
      }, label: action == 'cancel' ? 'إلغاء رسالة جماعية' : 'إكمال رسالة جماعية');
      final row = {
        'action': action,
        'title': open.titleAr,
        'status': open.statusAr,
        'sent': open.sent,
        'total': open.total,
        'remaining': open.remaining,
        'pause_reason': ?open.pauseReasonAr,
        'awaiting_confirm': true,
      };
      return AssistantToolResult.success(name, [row], extra: {'action_id': actionId, ...row});
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

/// قالب جاهز أو نص يكتبه صاحب المحل ← يُرفع لواتساب للموافقة.
class ProposeCampaignTemplateTool extends _CampaignExec {
  const ProposeCampaignTemplateTool(super.b, super.canOpen);

  @override
  String get name => 'propose_campaign_template';
  @override
  Map<String, AssistantArgSpec> get args => const {
    'ready': AssistantArgSpec(AssistantArgType.string),
    'title': AssistantArgSpec(AssistantArgType.string),
    'body': AssistantArgSpec(AssistantArgType.string),
  };

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    final no = denied();
    if (no != null) return no;
    final readyName = _str(args['ready']);
    final body = _str(args['body']);
    try {
      if (body != null) {
        final problem = waCampaignTemplateProblemAr(body);
        if (problem != null) {
          return AssistantToolResult.success(name, [
            {'problem': problem, 'body': body},
          ]);
        }
        final title = _str(args['title']) ?? 'قالبي';
        final actionId = AssistantActions.register((_) async {
          final r = await b.saveAndSubmit(title: title, body: body);
          return r.ok ? null : (r.messageAr ?? 'تعذّر إرسال القالب.');
        }, label: 'قالب رسالة جماعية');
        final row = {
          'title': title,
          'body': body,
          'sample': '${waCampaignRender(body, customer: 'أحمد', car: 'كامري', offer: 'خصم 10%')}\n\n$waCampaignFooterAr',
          'awaiting_confirm': true,
        };
        return AssistantToolResult.success(name, [row], extra: {'action_id': actionId, ...row});
      }
      final ready = await b.readyCatalog();
      final used = {for (final t in await b.templates()) t.readyKey};
      final free = ready.where((r) => !used.contains(r.key)).toList();
      WaReadyTemplate? pick;
      if (readyName != null) {
        final n = _norm(readyName);
        final hits = [
          for (final r in free)
            if (_norm(r.titleAr) == n || _norm(r.titleAr).contains(n) || n.contains(_norm(r.titleAr))) r,
        ];
        pick = hits.length == 1 ? hits.first : null;
      }
      if (pick == null) {
        final labels = [for (final r in free) r.titleAr];
        if (labels.isEmpty) {
          return AssistantToolResult.success(name, [{'all_ready_used': true}]);
        }
        return AssistantToolResult.success(
          name,
          [{'ask_ready': true, 'choices': labels}],
          extra: {
            'ambiguous': true,
            'candidates': [for (final l in labels.take(8)) {'label': l}],
            'candidates_total': labels.length,
          },
        );
      }
      final chosen = pick;
      final actionId = AssistantActions.register((_) async {
        final r = await b.useReady(chosen.key);
        return r.ok ? null : (r.messageAr ?? 'تعذّر إرسال القالب.');
      }, label: 'قالب رسالة جماعية');
      final row = {
        'title': chosen.titleAr,
        'body': chosen.bodyAr,
        'sample': '${waCampaignRender(chosen.bodyAr, customer: 'أحمد', car: 'كامري', offer: 'خصم 10%')}\n\n$waCampaignFooterAr',
        'awaiting_confirm': true,
      };
      return AssistantToolResult.success(name, [row], extra: {'action_id': actionId, ...row});
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}
