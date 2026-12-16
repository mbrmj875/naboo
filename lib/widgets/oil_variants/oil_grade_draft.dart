import 'package:flutter/material.dart';

import '../../services/pricing/markup_pricing.dart';
import '../../utils/iraqi_currency_format.dart';

/// عبوة بيع لزوجة (علبة / كوارت / …).
class OilGradePackDraft {
  OilGradePackDraft({
    String unitName = '',
    String unitSymbol = '',
    String factor = '1',
  })  : unitNameCtrl = TextEditingController(text: unitName),
        unitSymbolCtrl = TextEditingController(text: unitSymbol),
        factorCtrl = TextEditingController(text: factor),
        sellCtrl = TextEditingController(),
        barcodeCtrl = TextEditingController();

  final TextEditingController unitNameCtrl;
  final TextEditingController unitSymbolCtrl;
  final TextEditingController factorCtrl;
  final TextEditingController sellCtrl;
  final TextEditingController barcodeCtrl;

  void dispose() {
    unitNameCtrl.dispose();
    unitSymbolCtrl.dispose();
    factorCtrl.dispose();
    sellCtrl.dispose();
    barcodeCtrl.dispose();
  }
}

/// صف لزوجة ضمن عائلة زيت.
class OilGradeDraft {
  OilGradeDraft({
    String viscosity = '',
    String qtyLiters = '0',
    String buy = '0',
    String sell = '0',
    String low = '0',
    String markup = '',
    this.gradeRowId,
    this.linkedProductId,
  })  : viscosityCtrl = TextEditingController(text: viscosity),
        markupCtrl = TextEditingController(text: markup),
        lowCtrl = TextEditingController(text: low),
        qtyCtrl = TextEditingController(text: qtyLiters),
        buyCtrl = TextEditingController(text: buy),
        sellCtrl = TextEditingController(text: sell),
        barcodeCtrl = TextEditingController(),
        packs = <OilGradePackDraft>[];

  /// صف [product_oil_grades] عند التعديل.
  final int? gradeRowId;

  /// صنف المخزون المرتبط باللزوجة.
  final int? linkedProductId;

  final TextEditingController viscosityCtrl;

  /// للنزول إلى بطاقة اللزوجة ووضع المؤشر في خانتها بعد الإضافة.
  final GlobalKey cardKey = GlobalKey();
  final FocusNode viscosityFocus = FocusNode();

  final TextEditingController qtyCtrl;
  final TextEditingController buyCtrl;
  final TextEditingController sellCtrl;
  final TextEditingController barcodeCtrl;

  /// حدّ تنبيه النقص لهذه اللزوجة باللتر (0 = بلا تنبيه).
  final TextEditingController lowCtrl;
  final List<OilGradePackDraft> packs;

  /// نسبة الربح على شراء اللتر (1-أ)، مربوطة بسعر بيع اللتر بالاتجاهين.
  final TextEditingController markupCtrl;
  bool _applyingMarkup = false;

  double? get markupPercent => MarkupPricing.parsePercent(markupCtrl.text);

  int get _buy => IraqiCurrencyFormat.parseIqdInt(buyCtrl.text);
  int get _sell => IraqiCurrencyFormat.parseIqdInt(sellCtrl.text);

  void _set(TextEditingController c, String v) {
    if (c.text == v) return;
    _applyingMarkup = true;
    c.text = v;
    _applyingMarkup = false;
  }

  /// كُتبت النسبة: بيع اللتر = الشراء × (1 + النسبة) لأقرب 250 للأعلى.
  void onMarkupEdited() {
    if (_applyingMarkup) return;
    final p = markupPercent;
    final sell = p == null ? null : MarkupPricing.sellFromMarkup(_buy, p);
    if (sell != null) _set(sellCtrl, IraqiCurrencyFormat.formatInt(sell));
  }

  /// كُتب بيع اللتر: تُحدَّث النسبة.
  void onSellEdited() {
    if (_applyingMarkup) return;
    final m = MarkupPricing.markupFromPrices(_buy, _sell);
    if (m != null && m >= 0 && _sell > 0) _set(markupCtrl, MarkupPricing.format(m));
  }

  /// تغيّر شراء اللتر: البيع من النسبة إن كُتبت، وإلا تُحدَّث النسبة.
  void onBuyEdited() {
    if (_applyingMarkup) return;
    final p = markupPercent;
    if (p == null) {
      onSellEdited();
      return;
    }
    final sell = MarkupPricing.sellFromMarkup(_buy, p);
    if (sell != null) _set(sellCtrl, IraqiCurrencyFormat.formatInt(sell));
  }

  /// كل خانات هذه اللزوجة (لمعرفة اللزوجة التي فيها المؤشر).
  Iterable<TextEditingController> get allControllers sync* {
    yield viscosityCtrl;
    yield qtyCtrl;
    yield buyCtrl;
    yield sellCtrl;
    yield barcodeCtrl;
    yield lowCtrl;
    yield markupCtrl;
    for (final p in packs) {
      yield p.unitNameCtrl;
      yield p.unitSymbolCtrl;
      yield p.factorCtrl;
      yield p.sellCtrl;
      yield p.barcodeCtrl;
    }
  }

  void dispose() {
    viscosityFocus.dispose();
    markupCtrl.dispose();
    viscosityCtrl.dispose();
    qtyCtrl.dispose();
    buyCtrl.dispose();
    sellCtrl.dispose();
    barcodeCtrl.dispose();
    lowCtrl.dispose();
    for (final p in packs) {
      p.dispose();
    }
  }
}

/// أين ذهب باركود قرأه القارئ في شاشة العائلة.
enum GradeScanOutcome {
  /// كُتب في خانة باركود لزوجة موجودة.
  filled,

  /// كل اللزوجات لها باركود: فُتحت لزوجة جديدة بهذا الباركود.
  added,

  /// الباركود مكتوب في لزوجة أخرى من العائلة: لم يُكتب.
  duplicate,
}

/// يوجّه باركود القارئ إلى لزوجات العائلة (قرار المالك 2026-12-16): الباركود
/// للزوجة لا للعائلة. الترتيب: اللزوجة التي فيها المؤشر ([focused] إحدى
/// خاناتها؛ تُستبدل قيمتها إن كان المؤشر في خانة الباركود نفسها، وإلا تُعبّأ إن
/// كانت فارغة) ← أول لزوجة بلا باركود ← لزوجة جديدة في الأسفل.
({GradeScanOutcome outcome, OilGradeDraft grade}) routeScannedBarcodeToGrades(
  List<OilGradeDraft> grades,
  String code, {
  TextEditingController? focused,
}) {
  final c = code.trim();
  final key = c.toUpperCase();
  OilGradeDraft? holder;
  for (final g in grades) {
    if (g.barcodeCtrl.text.trim().toUpperCase() == key) {
      holder = g;
      break;
    }
  }
  if (holder != null) {
    return (outcome: GradeScanOutcome.duplicate, grade: holder);
  }
  OilGradeDraft? target;
  if (focused != null) {
    for (final g in grades) {
      if (identical(g.barcodeCtrl, focused)) {
        target = g;
        break;
      }
      if (g.barcodeCtrl.text.trim().isEmpty &&
          g.allControllers.any((x) => identical(x, focused))) {
        target = g;
        break;
      }
    }
  }
  target ??= grades.cast<OilGradeDraft?>().firstWhere(
    (g) => g!.barcodeCtrl.text.trim().isEmpty,
    orElse: () => null,
  );
  if (target != null) {
    target.barcodeCtrl.text = c;
    return (outcome: GradeScanOutcome.filled, grade: target);
  }
  final added = OilGradeDraft()..barcodeCtrl.text = c;
  grades.add(added);
  return (outcome: GradeScanOutcome.added, grade: added);
}

/// الخانة التي فيها المؤشر الآن، بعد حذف أول حرف من المسح تسرّب إليها:
/// مستمع القارئ يترك الحرف الأول يمر قبل أن يعرف أنه مسح لا كتابة.
TextEditingController? focusedFieldAfterScan(String code) {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null || code.isEmpty) return null;
  final st = ctx is StatefulElement && ctx.state is EditableTextState
      ? ctx.state as EditableTextState
      : ctx.findAncestorStateOfType<EditableTextState>();
  if (st == null) return null;
  final ctrl = st.widget.controller;
  final sel = ctrl.selection;
  final at = sel.isValid && sel.isCollapsed ? sel.baseOffset : -1;
  if (at > 0 && at <= ctrl.text.length && ctrl.text[at - 1] == code[0]) {
    ctrl.value = TextEditingValue(
      text: ctrl.text.substring(0, at - 1) + ctrl.text.substring(at),
      selection: TextSelection.collapsed(offset: at - 1),
    );
  }
  return ctrl;
}

/// قوالب لزوجة زيت شائعة (كتالوج الغيار + عائلات المخزون).
const kCommonOilViscosities = [
  '0W8',
  '0W16',
  '0W20',
  '0W30',
  '5W20',
  '5W30',
  '5W40',
  '10W30',
  '10W40',
  '15W40',
  '20W50',
];

/// قوالب درجة هيدروليك شائعة.
const kCommonHydraulicGrades = [
  'ISO VG 32',
  'ISO VG 46',
  'ISO VG 68',
  'AW 32',
  'AW 46',
  'ATF DEXRON',
];

/// قوالب عبوات شائعة (الاسم + معامل لتر). اللتر نفسه مضمّن تلقائياً.
const kOilPackPresets = <({String name, String symbol, String factor})>[
  (name: 'لتران', symbol: 'L', factor: '2'),
  (name: '3 لترات', symbol: 'L', factor: '3'),
  (name: '4 لترات', symbol: 'L', factor: '4'),
  (name: '5 لترات', symbol: 'L', factor: '5'),
  (name: 'كوارت', symbol: 'qt', factor: '0.946'),
];

