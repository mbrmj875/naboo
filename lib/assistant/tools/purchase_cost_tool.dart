import '../../home/employee_access_policy.dart';
import '../../navigation/content_navigation.dart';
import '../../services/permission_service.dart';
import '../../services/stock/purchase_costs_repository.dart';
import '../../services/stock/purchase_list_repository.dart';
import '../../utils/iqd_money.dart';
import '../assistant_tool.dart';
import '../assistant_tool_guard.dart';
import '../assistant_tool_result.dart';
import '../exec/assistant_actions.dart';

/// ما تحتاجه الأداة من قوائم المشتريات. منفصل حتى تُختبر بلا قاعدة.
abstract class PurchaseCostBackend {
  Future<List<PurchaseList>> lists();
  Future<List<String>> typeNames();
  Future<LateCostPreview> previewLate(PurchaseCost c);

  /// null نجاح، وإلا رسالة.
  Future<String?> saveDraft(PurchaseCost c);
  Future<String?> addLate(PurchaseCost c, String actor);
  Future<String?> undo(PurchaseCost c, {required bool late, required String actor});
}

class RepoPurchaseCostBackend implements PurchaseCostBackend {
  const RepoPurchaseCostBackend();

  PurchaseCostsRepository get _c => PurchaseCostsRepository.instance;

  @override
  Future<List<PurchaseList>> lists() => PurchaseListRepository.instance.listAll(limit: 60);

  @override
  Future<List<String>> typeNames() => _c.typeNames();

  @override
  Future<LateCostPreview> previewLate(PurchaseCost c) => _c.previewLate(c);

  @override
  Future<String?> saveDraft(PurchaseCost c) async {
    try {
      await _c.saveDraftCost(c);
      return null;
    } catch (e) {
      return e is ArgumentError ? '${e.message}' : '$e';
    }
  }

  @override
  Future<String?> addLate(PurchaseCost c, String actor) async {
    final r = await _c.addLateCost(c, actor: actor);
    return r.ok ? null : r.message;
  }

  @override
  Future<String?> undo(PurchaseCost c, {required bool late, required String actor}) async {
    if (!late) {
      await _c.deleteDraftCost(c.globalId);
      return null;
    }
    final r = await _c.deletePostedCost(c.globalId, actor: actor);
    return r.ok ? null : r.message;
  }
}

/// «أضف نقل 25 ألف على قائمة اليوم»: مصروف على قائمة مشتريات.
///
/// على المسودة يُحفظ مسودة ويدخل الكلفة الواصلة عند «حفظ واستلام». على
/// القائمة المستلمة يرفع كلفة ما بقي من بضاعتها، وحصة ما بيع مصروف عادي،
/// والبطاقة تعرض الرقمين قبل التأكيد. لا كتابة قبل زر البطاقة.
class ProposePurchaseCostTool extends AssistantTool {
  const ProposePurchaseCostTool({
    required this.canOpen,
    this.backend = const RepoPurchaseCostBackend(),
  });

  final bool Function(String routeId) canOpen;
  final PurchaseCostBackend backend;

  static const toolName = 'propose_purchase_cost';

  @override
  String get name => toolName;

  @override
  List<String> get requiredPermissions => const [PermissionKeys.inventoryView];

  @override
  Map<String, AssistantArgSpec> get args => const {
    'amount': AssistantArgSpec(AssistantArgType.integer, required: true),
    'type': AssistantArgSpec(AssistantArgType.string, required: true),
    // اسم المورّد أو التاريخ (yyyy-mm-dd) أو «اليوم» أو «امس».
    'list': AssistantArgSpec(AssistantArgType.string),
    'list_id': AssistantArgSpec(AssistantArgType.string),
    'pay_mode': AssistantArgSpec(
      AssistantArgType.string,
      allowed: {'cash', 'account', 'outside'},
    ),
    'note': AssistantArgSpec(AssistantArgType.string),
  };

  static String _norm(String s) => s
      .trim()
      .toLowerCase()
      .replaceAll(RegExp('[أإآ]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .replaceAll(RegExp(r'\s+'), ' ');

  static String? _s(Object? v) {
    final t = v?.toString().trim();
    return t == null || t.isEmpty ? null : t;
  }

  static String _day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String label(PurchaseList l) {
    final who = l.supplierName.trim().isEmpty ? 'بلا مورّد' : l.supplierName.trim();
    final lines = l.lineCount > 0 ? ' · ${l.lineCount} صنف' : '';
    final total = l.total > 0 ? ' · ${_money(l.total)}' : '';
    return '$who · ${_day(l.listDate)} · ${l.isDraft ? 'مسودة' : 'مستلمة'}$lines$total';
  }

  static String _money(double v) {
    final s = v.round().toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }

  /// أسماء أزرار مميّزة: قائمتان لنفس المورّد واليوم والمجموع كانتا تظهران
  /// زراً واحداً، والضغط عليه يرجع السؤال نفسه. المكرر يأخذ رقماً «(2)».
  static Map<String, String> labelsById(List<PurchaseList> lists) {
    final out = <String, String>{};
    final seen = <String, int>{};
    for (final l in lists) {
      final base = label(l);
      final n = (seen[base] ?? 0) + 1;
      seen[base] = n;
      out[l.globalId] = n == 1 ? base : '$base ($n)';
    }
    return out;
  }

  /// القوائم التي يقصدها النص: مورّد أو تاريخ. بلا نص: مسودات اليوم وأمس.
  static List<PurchaseList> match(List<PurchaseList> all, String? q, DateTime now) {
    final today = _day(now);
    final yesterday = _day(now.subtract(const Duration(days: 1)));
    if (q == null) {
      final drafts = [for (final l in all) if (l.isDraft) l];
      if (drafts.length == 1) return drafts;
      final recent = [
        for (final l in all)
          if (_day(l.listDate) == today || _day(l.listDate) == yesterday) l,
      ];
      return recent.isNotEmpty ? recent : drafts;
    }
    final nq = _norm(q);
    final names = labelsById(all);
    final byExact = [for (final l in all) if (names[l.globalId] == q.trim()) l];
    if (byExact.isNotEmpty) return byExact;
    final String? day = switch (nq) {
      'اليوم' || 'today' || 'قائمه اليوم' => today,
      'امس' || 'البارحه' || 'yesterday' => yesterday,
      _ => RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(nq) ? nq : null,
    };
    if (day != null) return [for (final l in all) if (_day(l.listDate) == day) l];
    return [
      for (final l in all)
        if (l.supplierName.trim().isNotEmpty &&
            (_norm(l.supplierName).contains(nq) || nq.contains(_norm(l.supplierName))))
          l,
    ];
  }

  static String pickType(List<String> types, String q) {
    final nq = _norm(q);
    for (final t in types) {
      if (_norm(t) == nq) return t;
    }
    for (final t in types) {
      final nt = _norm(t);
      if (nt.contains(nq) || nq.contains(nt)) return t;
    }
    if (nq.contains('عمال') || nq.contains('تحميل') || nq.contains('تنزيل') || nq.contains('حمال')) {
      return types.firstWhere((t) => t.startsWith('عمال'), orElse: () => 'أخرى');
    }
    if (nq.contains('شحن') || nq.contains('كروه') || nq.contains('اجره')) {
      return types.firstWhere((t) => t == 'نقل', orElse: () => 'أخرى');
    }
    return 'أخرى';
  }

  AssistantToolResult _ask(String ask, List<String> labels, Map<String, Object?> more) =>
      AssistantToolResult.success(
        name,
        [
          {ask: true, 'choices': labels, ...more},
        ],
        extra: {
          'ambiguous': true,
          'candidates': [
            for (final l in labels.take(8)) {'label': l},
          ],
          'candidates_total': labels.length,
        },
      );

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    const route = AppContentRoutes.inventoryPurchaseOrders;
    if (!canOpen(route)) {
      final key = EmployeeAccessPolicy.permissionKeyForRoute(route);
      return AssistantToolResult.failure(
        name,
        'forbidden',
        needs: key,
        needsLabel: key == null ? 'قوائم المشتريات' : AssistantToolGuard.labelFor(key),
      );
    }
    final rawAmount = args['amount'];
    final amount = rawAmount is num ? rawAmount : num.tryParse('$rawAmount');
    if (amount == null || amount <= 0 || amount > 1e10) {
      return AssistantToolResult.failure(name, 'bad_args:amount');
    }
    final typeQ = _s(args['type']);
    if (typeQ == null) return AssistantToolResult.failure(name, 'bad_args:type');

    final all = await backend.lists();
    final wantId = _s(args['list_id']);
    final hits = wantId != null
        ? [for (final l in all) if (l.globalId == wantId) l]
        : match(all, _s(args['list']), ctx.clock);
    if (hits.isEmpty) {
      return AssistantToolResult.success(name, [
        {'no_list': true, 'list': ?_s(args['list'])},
      ]);
    }
    if (hits.length > 1) {
      final names = labelsById(all);
      return _ask('ask_list', [for (final l in hits) names[l.globalId]!], {
        'ids': [for (final l in hits) l.globalId],
      });
    }
    final list = hits.single;

    final payQ = _s(args['pay_mode']) ?? 'cash';
    final pay = CostPayMode.parse(payQ);
    if (pay == CostPayMode.account && list.supplierId == null) {
      // الدين يُسجَّل على مورّد القائمة. قائمة بلا مورّد: يُسأل عن طريقة أخرى.
      return _ask('ask_pay', [CostPayMode.cash.label, CostPayMode.outside.label], {
        'reason': 'list_has_no_supplier',
      });
    }

    final types = await backend.typeNames();
    final type = pickType(types, typeQ);
    final note = [
      if (type == 'أخرى' && _norm(typeQ) != _norm('أخرى')) typeQ,
      ?_s(args['note']),
    ].join(' · ');
    final cost = PurchaseCost(
      listGid: list.globalId,
      typeName: type,
      amount: amount.toDouble(),
      payMode: pay,
      creditorSupplierId: pay == CostPayMode.account ? list.supplierId : null,
      creditorName: pay == CostPayMode.account ? list.supplierName : null,
      note: note.isEmpty ? null : note,
      phase: list.isDraft ? 'pre' : 'late',
      createdBy: ctx.userName,
    );
    final late = !list.isDraft;
    LateCostPreview? preview;
    if (late) preview = await backend.previewLate(cost);
    final actor = ctx.userName ?? '';

    final actionId = AssistantActions.register(
      (_) => late ? backend.addLate(cost, actor) : backend.saveDraft(cost),
      undo: () => backend.undo(cost, late: late, actor: actor),
      label: '$type ${amount.toInt()} على قائمة ${label(list)}',
    );
    final row = <String, Object?>{
      'list': label(list),
      'list_id': list.globalId,
      'list_status': list.isDraft ? 'draft' : 'received',
      'type': type,
      'amount_fils': IqdMoney.toFils(amount.toDouble()),
      'pay_mode': pay.name,
      'pay_label': pay.label,
      'note': ?cost.note,
      if (preview != null) 'capitalized_fils': IqdMoney.toFils(preview.capitalized),
      if (preview != null) 'expensed_fils': IqdMoney.toFils(preview.expensed),
      'awaiting_confirm': true,
    };
    return AssistantToolResult.success(name, [row], extra: {'action_id': actionId, ...row});
  }
}
