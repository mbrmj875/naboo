// أدوات المساعد لملصقات الباركود (ب5): بطاقة تأكيد قبل أي طباعة أو ضبط.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/assistant/assistant_access.dart';
import 'package:naboo/assistant/assistant_tool.dart';
import 'package:naboo/assistant/assistant_tool_registry.dart';
import 'package:naboo/assistant/exec/assistant_actions.dart';
import 'package:naboo/assistant/tools/barcode_label_tools.dart';
import 'package:naboo/assistant/ui/assistant_card_mapper.dart';
import 'package:naboo/assistant/ui/assistant_view_models.dart';
import 'package:naboo/printing/barcode_label.dart';
import 'package:naboo/services/barcode_label_repository.dart';

bool _none(String _) => false;

LabelProduct _p(
  int id,
  String name, {
  String bc = '',
  double qty = 3,
  double price = 1000,
  double? printed,
}) => LabelProduct(
  id: id,
  globalId: 'g-$id',
  name: name,
  barcode: bc,
  price: price,
  qty: qty,
  printedPrice: printed,
);

class _Fake extends BarcodeLabelBackend {
  bool ready = true;
  final all = [
    _p(1, 'زيت كاسترول 5W-30', qty: 4),
    _p(2, 'زيت كاسترول 10W-40', qty: 2),
    _p(3, 'بيبسي', bc: '6281000000013', price: 750, printed: 500),
    _p(4, 'فلتر هواء', qty: 0),
  ];
  final printed = <List<LabelPick>>[];
  BarcodeLabelPaper p = const BarcodeLabelPaper();
  BarcodeLabelDesign d = const BarcodeLabelDesign();

  @override
  Future<List<LabelProduct>> list(LabelTab tab, {String query = ''}) async => [
    for (final x in all)
      if (BarcodeLabelRepository.inTab(x, tab) && x.name.contains(query)) x,
  ];
  @override
  Future<bool> printerReady() async => ready;
  @override
  Future<String?> printLabels(
    List<LabelPick> picks,
    AssistantToolContext ctx,
  ) async {
    printed.add(picks);
    return null;
  }

  @override
  Future<BarcodeLabelPaper> paper() async => p;
  @override
  Future<void> savePaper(BarcodeLabelPaper x) async => p = x;
  @override
  Future<BarcodeLabelDesign> design() async => d;
  @override
  Future<void> saveDesign(BarcodeLabelDesign x) async => d = x;
}

void main() {
  late _Fake fake;
  late AssistantToolRegistry reg;
  final owner = const AssistantToolContext(
    isOwner: true,
    can: _none,
    level: AssistantLevel.full,
  ).forTurn('t');

  setUp(() {
    fake = _Fake();
    reg = AssistantToolRegistry(tools: buildBarcodeLabelTools(backend: fake));
  });

  test('الأسماء', () => expect(reg.names.toSet(), barcodeLabelToolNames));

  test('بلا باركود: بطاقة بعدد المخزون، ولا طباعة قبل الضغط', () async {
    final r = await reg.execute('propose_barcode_labels', {
      'mode': 'missing',
    }, owner);
    expect(r.rows.single['products'], 3);
    expect(r.rows.single['labels'], 4 + 2 + 1);
    expect(fake.printed, isEmpty);
    final card = AssistantCardMapper.fromResult(r);
    expect(card, isA<AssistantConfirmCard>());
    await AssistantActions.run(r.extra['action_id'] as String);
    expect(fake.printed.single.map((e) => e.copies), [4, 2, 1]);
  });

  test('تغيّر سعره: البيبسي مع سعره القديم', () async {
    final r = await reg.execute('propose_barcode_labels', {
      'mode': 'price_changed',
    }, owner);
    expect(r.rows.single['products'], 1);
    expect((r.extra['lines'] as List).single, contains('500 ← 750'));
  });

  test('منتج باسمه وعدد: واحد أو سؤال أو غير موجود', () async {
    var r = await reg.execute('propose_barcode_labels', {
      'mode': 'product',
      'product': 'بيبسي',
      'copies': 10,
    }, owner);
    expect(r.rows.single['labels'], 10);
    r = await reg.execute('propose_barcode_labels', {
      'mode': 'product',
      'product': 'كاسترول',
    }, owner);
    expect(r.rows.single['ask_product'], isTrue);
    expect(r.rows.single['candidates'], hasLength(2));
    r = await reg.execute('propose_barcode_labels', {
      'mode': 'product',
      'product': 'شاي',
    }, owner);
    expect(r.rows.single['not_found'], isTrue);
  });

  test('بلا طابعة ملصقات: يقول ذلك', () async {
    fake.ready = false;
    final r = await reg.execute('propose_barcode_labels', {
      'mode': 'missing',
    }, owner);
    expect(r.rows.single['no_label_printer'], isTrue);
    expect(r.extra['action_id'], isNull);
  });

  test('الضبط: قبل ← بعد، ويُحفظ عند الضغط، ويتراجع', () async {
    final r = await reg.execute('propose_barcode_label_setup', {
      'width_mm': 40,
      'height_mm': 30,
      'per_row': 2,
      'style': 'minimal',
      'show_price': false,
    }, owner);
    expect(fake.p.widthMm, 50);
    final card = AssistantCardMapper.fromResult(r) as AssistantConfirmCard;
    expect(card.changes.map((c) => c.$1), [
      'المقاس',
      'في الصف',
      'التصميم',
      'يظهر',
    ]);
    final id = r.extra['action_id'] as String;
    await AssistantActions.run(id);
    expect(fake.p.label, '40 × 30 مم');
    expect(fake.p.perRow, 2);
    expect(fake.d.style, BarcodeLabelStyle.minimal);
    expect(fake.d.showPrice, isFalse);
    await AssistantActions.undo(id);
    expect(fake.p.widthMm, 50);
    expect(fake.d.style, BarcodeLabelStyle.priceTag);
  });

  test('الضبط بلا تغيير: unchanged مع المتاح', () async {
    final r = await reg.execute('propose_barcode_label_setup', {
      'style': 'priceTag',
    }, owner);
    expect(r.rows.single['unchanged'], isTrue);
    expect(r.rows.single['sizes'], contains('40×30'));
  });

  test('قيم خاطئة تُرفض', () async {
    var r = await reg.execute('propose_barcode_label_setup', {
      'per_row': 5,
    }, owner);
    expect(r.rows, isEmpty);
    r = await reg.execute('propose_barcode_labels', {
      'mode': 'missing',
      'copies': 0,
    }, owner);
    expect(r.rows, isEmpty);
  });
}
