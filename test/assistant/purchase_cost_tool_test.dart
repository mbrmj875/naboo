import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/assistant/assistant_access.dart';
import 'package:naboo/assistant/assistant_tool.dart';
import 'package:naboo/assistant/exec/assistant_actions.dart';
import 'package:naboo/assistant/tools/purchase_cost_tool.dart';
import 'package:naboo/assistant/ui/assistant_card_mapper.dart';
import 'package:naboo/assistant/ui/assistant_view_models.dart';
import 'package:naboo/services/stock/purchase_costs_repository.dart';
import 'package:naboo/services/stock/purchase_list_repository.dart';
import 'package:naboo/services/stock/stock_engine.dart';

class _FakeBackend implements PurchaseCostBackend {
  _FakeBackend(this.all);
  final List<PurchaseList> all;
  final calls = <String>[];
  PurchaseCost? last;

  @override
  Future<List<PurchaseList>> lists() async => all;
  @override
  Future<List<String>> typeNames() async => PurchaseCostsRepository.builtinTypes;
  @override
  Future<LateCostPreview> previewLate(PurchaseCost c) async =>
      LateCostPreview(capitalized: c.amount * 0.6, expensed: c.amount * 0.4);
  @override
  Future<String?> saveDraft(PurchaseCost c) async {
    calls.add('draft');
    last = c;
    return null;
  }

  @override
  Future<String?> addLate(PurchaseCost c, String actor) async {
    calls.add('late:$actor');
    last = c;
    return null;
  }

  @override
  Future<String?> undo(PurchaseCost c, {required bool late, required String actor}) async {
    calls.add('undo:$late');
    return null;
  }
}

PurchaseList _l(String gid, String supplier, DateTime d, {String status = 'draft', int? sid = 3}) =>
    PurchaseList(
      globalId: gid,
      supplierId: sid,
      supplierName: supplier,
      listDate: d,
      place: StockPlace.store,
      status: status,
    );

void main() {
  final now = DateTime(2026, 12, 1, 10);
  final ctx = AssistantToolContext(
    isOwner: true,
    can: (_) => false,
    level: AssistantLevel.full,
    now: now,
    userName: 'المالك',
  ).forTurn('t1');

  setUp(AssistantActions.reset);

  test('مسودة واحدة: بطاقة تأكيد، ولا كتابة قبل الزر', () async {
    final b = _FakeBackend([
      _l('a', 'شركة الرافدين', now),
      _l('b', 'الوكيل', now.subtract(const Duration(days: 9)), status: 'received'),
    ]);
    final t = ProposePurchaseCostTool(canOpen: (_) => true, backend: b);
    final r = await t.run({'amount': 25000, 'type': 'كروة'}, ctx);
    expect(r.ok, isTrue);
    expect(r.extra['type'], 'نقل');
    expect(r.extra['list_status'], 'draft');
    expect(r.extra['amount_fils'], 25000000);
    expect(b.calls, isEmpty);
    final card = AssistantCardMapper.fromResult(r);
    expect(card, isA<AssistantConfirmCard>());
    await AssistantActions.run(r.extra['action_id']! as String);
    expect(b.calls, ['draft']);
    expect(b.last!.phase, 'pre');
    expect(b.last!.payMode, CostPayMode.cash);
  });

  test('قائمة مستلمة بالمورد: معاينة الكلفة ثم إضافة متأخرة', () async {
    final b = _FakeBackend([
      _l('a', 'شركة الرافدين', now.subtract(const Duration(days: 3)), status: 'received'),
      _l('b', 'الوكيل', now),
    ]);
    final t = ProposePurchaseCostTool(canOpen: (_) => true, backend: b);
    final r = await t.run({'amount': 10000, 'type': 'عمال', 'list': 'الرافدين', 'pay_mode': 'account'}, ctx);
    expect(r.extra['list_status'], 'received');
    expect(r.extra['type'], 'عمال تحميل وتنزيل');
    expect(r.extra['capitalized_fils'], 6000000);
    expect(r.extra['expensed_fils'], 4000000);
    await AssistantActions.run(r.extra['action_id']! as String);
    expect(b.calls, ['late:المالك']);
    expect(b.last!.creditorSupplierId, 3);
  });

  test('أكثر من قائمة: سؤال بأزرار، والجواب بالمعرّف', () async {
    final b = _FakeBackend([_l('a', 'الرافدين', now), _l('b', 'الوكيل', now)]);
    final t = ProposePurchaseCostTool(canOpen: (_) => true, backend: b);
    final r = await t.run({'amount': 5000, 'type': 'جمرك'}, ctx);
    expect(r.extra['ambiguous'], isTrue);
    final ids = (r.rows.single['ids']! as List).cast<String>();
    final r2 = await t.run({'amount': 5000, 'type': 'جمرك', 'list_id': ids.last}, ctx);
    expect(r2.extra['list'], contains('الوكيل'));
  });

  test('نوع غير معروف يصير «أخرى» والنص ملاحظة، ودين بلا مورد يُسأل', () async {
    final b = _FakeBackend([_l('a', '', now, sid: null)]);
    final t = ProposePurchaseCostTool(canOpen: (_) => true, backend: b);
    final r = await t.run({'amount': 3000, 'type': 'ثلج'}, ctx);
    expect(r.extra['type'], 'أخرى');
    expect(r.extra['note'], 'ثلج');
    final r2 = await t.run({'amount': 3000, 'type': 'نقل', 'pay_mode': 'account'}, ctx);
    expect(r2.rows.single['ask_pay'], isTrue);
  });

  test('بلا صلاحية فتح القوائم: رفض', () async {
    final t = ProposePurchaseCostTool(canOpen: (_) => false, backend: _FakeBackend([]));
    final r = await t.run({'amount': 3000, 'type': 'نقل'}, ctx);
    expect(r.ok, isFalse);
  });

  test('اسم المورّد بأحرف لاتينية يطابق بلا حساسية للحالة', () {
    final all = [_l('a', 'TEST SUPPLIER', now, status: 'received'), _l('b', 'الوكيل', now)];
    expect(ProposePurchaseCostTool.match(all, 'test supplier', now).map((l) => l.globalId), ['a']);
  });

  test('قائمتان بنفس المورّد واليوم: زران مختلفان، والزر يختار واحدة', () {
    final all = [_l('a', 'TEST SUPPLIER', now, status: 'received'), _l('b', 'TEST SUPPLIER', now, status: 'received')];
    final names = ProposePurchaseCostTool.labelsById(all);
    expect(names['a'], isNot(names['b']));
    expect(ProposePurchaseCostTool.match(all, names['b'], now).map((l) => l.globalId), ['b']);
  });
}
