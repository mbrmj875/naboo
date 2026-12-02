// بطاقة تعديل مادة في معاينة الاستيراد قبل الحفظ (قرار المالك 2026-12-02):
// نفس حقول «إضافة منتج» — للزيت والهيدروليك: العائلة واللزوجة/الدرجة والكمية
// باللتر أو بالعبوة، وسعر اللتر، والعبوات؛ وللفلتر نوعه في بطاقة تبديل الزيت؛
// وللمادة العادية الاسم والباركود والتصنيف والماركة والأسعار والكمية والعبوة.
//
// لا يُكتب شيء في القاعدة هنا: التعديل على المسودة، والحفظ من زر المعاينة.

import 'package:flutter/material.dart';

import '../../theme/app_spacing.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../widgets/oil_variants/oil_grade_draft.dart'
    show kCommonHydraulicGrades, kCommonOilViscosities;
import '../fluid_import.dart';
import '../normalizers/packs.dart';
import '../product_preview.dart';

/// يفتح البطاقة؛ يعيد true إن حُفظ تعديل.
Future<bool> showImportRowEditSheet(
  BuildContext context,
  PreviewRow row,
) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _ImportRowEditSheet(row: row),
  );
  return saved ?? false;
}

class _PackCtrls {
  _PackCtrls({
    String name = '',
    String liters = '',
    String price = '',
    String barcode = '',
  }) : name = TextEditingController(text: name),
       liters = TextEditingController(text: liters),
       price = TextEditingController(text: price),
       barcode = TextEditingController(text: barcode);

  final TextEditingController name;
  final TextEditingController liters;
  final TextEditingController price;
  final TextEditingController barcode;

  void dispose() {
    name.dispose();
    liters.dispose();
    price.dispose();
    barcode.dispose();
  }
}

class _ImportRowEditSheet extends StatefulWidget {
  const _ImportRowEditSheet({required this.row});

  final PreviewRow row;

  @override
  State<_ImportRowEditSheet> createState() => _ImportRowEditSheetState();
}

class _ImportRowEditSheetState extends State<_ImportRowEditSheet> {
  late final ProductDraft d = widget.row.draft!;
  late final FluidPlan? f = d.fluid;

  final _c = <String, TextEditingController>{};
  final _packs = <_PackCtrls>[];

  /// للزيت: الكمية تُكتب باللتر أو بعدد إحدى العبوات (0 = لتر).
  int _qtyUnit = 0;
  String? _filterKind;
  String? _error;

  TextEditingController c(String key, [Object? v]) =>
      _c.putIfAbsent(key, () => TextEditingController(text: _txt(v)));

  static String _txt(Object? v) {
    if (v == null) return '';
    if (v is double) {
      return v == v.truncateToDouble() ? v.toInt().toString() : '$v';
    }
    return '$v';
  }

  static double? _num(String s) {
    final t = s.trim().replaceAll(',', '').replaceAll('٫', '.');
    if (t.isEmpty) return null;
    final ar = t.replaceAllMapped(
      RegExp('[٠-٩]'),
      (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
    );
    return double.tryParse(ar);
  }

  @override
  void initState() {
    super.initState();
    _filterKind = d.filterKind;
    final plan = f;
    if (plan != null) {
      c('family', plan.family);
      c('viscosity', plan.viscosity);
      c('qty', plan.liters);
      c('sell', plan.sellPerLiter.roundToDouble());
      c('buy', plan.buyPerLiter?.roundToDouble());
      for (final u in plan.units) {
        _packs.add(
          _PackCtrls(
            name: u.name,
            liters: _txt(u.factor),
            price: _txt(u.price?.roundToDouble()),
            barcode: u.barcode ?? '',
          ),
        );
      }
    } else {
      c('name', d.name);
      c('barcode', d.barcode);
      c('category', d.category);
      c('sell', d.sellPrice);
      c('buy', d.buyPrice);
      c('qty', d.qty);
      c('unit', d.unit);
      c('packName', d.pack?.unitName);
      c('packSize', d.pack?.factor);
      c('packPrice', d.packPrice);
    }
    c('brand', d.brand);
    c('minQty', d.minQty);
  }

  @override
  void dispose() {
    for (final x in _c.values) {
      x.dispose();
    }
    for (final p in _packs) {
      p.dispose();
    }
    super.dispose();
  }

  void _save() {
    final plan = f;
    if (plan != null) {
      final family = c('family').text.trim();
      final visc = c('viscosity').text.trim();
      final sell = _num(c('sell').text);
      final qty = _num(c('qty').text) ?? 0;
      if (family.isEmpty) return setState(() => _error = 'اكتب اسم العائلة');
      if (plan.kind.isFamily && visc.isEmpty) {
        return setState(
          () => _error = plan.kind == FluidKind.hydraulic
              ? 'اكتب الدرجة'
              : 'اكتب اللزوجة',
        );
      }
      if (sell == null || sell < 0) {
        return setState(() => _error = 'اكتب سعر بيع اللتر');
      }
      final units = <FluidUnit>[];
      for (final p in _packs) {
        final name = p.name.text.trim();
        final l = _num(p.liters.text);
        if (name.isEmpty && l == null) continue;
        if (name.isEmpty || l == null || l <= 0 || l == 1) {
          return setState(
            () => _error = 'كل عبوة تحتاج اسماً وعدد لترات أكبر من 1',
          );
        }
        final bc = p.barcode.text.trim();
        units.add(
          FluidUnit(
            name,
            l,
            price: _num(p.price.text),
            barcode: bc.isEmpty ? null : bc,
          ),
        );
      }
      final factor = _qtyUnit == 0 || _qtyUnit > units.length
          ? 1.0
          : units[_qtyUnit - 1].factor;
      plan
        ..family = family
        ..viscosity = plan.kind.isFamily ? visc : null
        ..liters = qty < 0 ? 0 : qty * factor
        ..sellPerLiter = sell
        ..buyPerLiter = _num(c('buy').text)
        ..units = units;
    } else {
      final name = c('name').text.trim();
      final sell = _num(c('sell').text);
      if (name.isEmpty) return setState(() => _error = 'اكتب اسم المادة');
      if (sell == null || sell < 0) {
        return setState(() => _error = 'اكتب سعر البيع');
      }
      final packName = c('packName').text.trim();
      final packSize = _num(c('packSize').text);
      if (packName.isNotEmpty && (packSize == null || packSize <= 1)) {
        return setState(() => _error = 'عدد الحبات في العبوة أكبر من 1');
      }
      d
        ..name = name
        ..barcode = c('barcode').text.trim()
        ..sellPrice = sell
        ..buyPrice = _num(c('buy').text)
        ..qty = _num(c('qty').text)
        ..unit = c('unit').text.trim().isEmpty ? null : c('unit').text.trim()
        ..pack = packName.isEmpty ? null : ParsedPack(packName, packSize!)
        ..packPrice = packName.isEmpty ? null : _num(c('packPrice').text);
      if (d.isFilter) {
        d
          ..filterKind = _filterKind
          ..category = filterCategoryFor(_filterKind);
      } else {
        d.category = c('category').text.trim();
      }
      d.categorySuggested = false;
      widget.row.warnings
        ..remove(PreviewWarning.categorySuggested)
        ..remove(PreviewWarning.noPriceZero);
    }
    d
      ..brand = c('brand').text.trim()
      ..minQty = _num(c('minQty').text);
    if (!widget.row.warnings.contains(PreviewWarning.editedByOwner)) {
      widget.row.warnings.add(PreviewWarning.editedByOwner);
    }
    Navigator.of(context).pop(true);
  }

  Widget _field(
    String key,
    String label, {
    bool number = false,
    String? hint,
    String? helper,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
    child: TextField(
      controller: c(key),
      keyboardType: number
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      decoration: OilChangeFormTheme.field(
        context: context,
        labelText: label,
        hintText: hint,
        helperText: helper,
      ),
    ),
  );

  Widget _pair(Widget a, Widget b) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: a),
      const SizedBox(width: AppSpacing.sm),
      Expanded(child: b),
    ],
  );

  Widget _section(String t) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.sm, bottom: AppSpacing.sm),
    child: Text(
      t,
      style: TextStyle(
        fontWeight: FontWeight.w800,
        color: OilChangeFormTheme.goldOf(context),
      ),
    ),
  );

  List<Widget> _fluidFields(FluidPlan plan) {
    final hyd = plan.kind == FluidKind.hydraulic;
    final presets = hyd ? kCommonHydraulicGrades : kCommonOilViscosities;
    return [
      _section(
        plan.kind.isFamily
            ? (hyd ? 'هيدروليك — عائلة ودرجة' : 'زيت — عائلة ولزوجة')
            : 'سائل باللتر',
      ),
      _field(
        'family',
        plan.kind.isFamily ? 'اسم العائلة' : 'اسم المادة',
        hint: 'مثال: كاسترول ماغناتك',
      ),
      _field('brand', 'الماركة'),
      if (plan.kind.isFamily) ...[
        _field('viscosity', hyd ? 'الدرجة' : 'اللزوجة'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final v in presets)
              ActionChip(
                label: Text(v),
                onPressed: () => setState(() => c('viscosity').text = v),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
      _section('الكمية'),
      _pair(
        _field('qty', 'الكمية', number: true),
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: DropdownButtonFormField<int>(
            initialValue: _qtyUnit,
            decoration: OilChangeFormTheme.field(
              context: context,
              labelText: 'بوحدة',
            ),
            items: [
              const DropdownMenuItem(value: 0, child: Text('لتر')),
              for (var i = 0; i < _packs.length; i++)
                DropdownMenuItem(
                  value: i + 1,
                  child: Text(
                    _packs[i].name.text.trim().isEmpty
                        ? 'عبوة ${i + 1}'
                        : _packs[i].name.text.trim(),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (v) => setState(() => _qtyUnit = v ?? 0),
          ),
        ),
      ),
      _section('سعر اللتر'),
      _pair(
        _field('buy', 'شراء اللتر', number: true),
        _field('sell', 'بيع اللتر', number: true),
      ),
      _field('minQty', 'حد النقص (لتر)', number: true),
      _section('عبوات البيع'),
      for (var i = 0; i < _packs.length; i++) _packRow(i),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          onPressed: () => setState(() => _packs.add(_PackCtrls())),
          icon: const Icon(Icons.add_rounded),
          label: const Text('إضافة عبوة'),
        ),
      ),
    ];
  }

  Widget _packRow(int i) {
    final p = _packs[i];
    InputDecoration dec(String l) =>
        OilChangeFormTheme.field(context: context, labelText: l, isDense: true);
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: OilChangeFormTheme.fieldContainerDecoration(context),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: p.name,
                  decoration: dec('اسم العبوة'),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: p.liters,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: dec('لترات'),
                ),
              ),
              IconButton(
                tooltip: 'حذف العبوة',
                onPressed: () => setState(() {
                  _packs.removeAt(i).dispose();
                  if (_qtyUnit > _packs.length) _qtyUnit = 0;
                }),
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: p.price,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: dec('سعر العبوة'),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  controller: p.barcode,
                  decoration: dec('باركود'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _plainFields() => [
    _section(d.isFilter ? 'فلتر' : 'المادة'),
    _field('name', 'اسم المادة'),
    _pair(_field('barcode', 'الباركود'), _field('brand', 'الماركة')),
    if (d.isFilter) ...[
      Text(
        'نوعه في بطاقة تبديل الزيت',
        style: TextStyle(color: OilChangeFormTheme.secondaryText(context)),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final k in const ['engine', 'air', 'gear', null])
            ChoiceChip(
              label: Text(filterCategoryFor(k)),
              selected: _filterKind == k,
              onSelected: (_) => setState(() => _filterKind = k),
            ),
        ],
      ),
      const SizedBox(height: AppSpacing.sm),
    ] else
      _field('category', 'التصنيف'),
    _section('السعر والكمية'),
    _pair(
      _field('buy', 'سعر الشراء', number: true),
      _field('sell', 'سعر البيع', number: true),
    ),
    _pair(
      _field('qty', 'الكمية', number: true),
      _field('unit', 'وحدة البيع', hint: 'قطعة'),
    ),
    _field('minQty', 'حد النقص', number: true),
    _section('العبوة'),
    _pair(
      _field('packName', 'اسم العبوة', hint: 'كارتون'),
      _field('packSize', 'عدد الحبات', number: true),
    ),
    _field('packPrice', 'سعر العبوة', number: true),
  ];

  @override
  Widget build(BuildContext context) {
    final plan = f;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.9,
        maxChildSize: 0.95,
        builder: (context, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.all(AppSpacing.md),
          children: [
            Text(
              'تعديل قبل الحفظ · سطر ${widget.row.sourceRow}',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
            Text(
              d.name,
              style: TextStyle(
                color: OilChangeFormTheme.secondaryText(context),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            ...(plan != null ? _fluidFields(plan) : _plainFields()),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            const SizedBox(height: AppSpacing.md),
            FilledButton.icon(
              onPressed: _save,
              icon: const Icon(Icons.check_rounded),
              label: const Text('حفظ التعديل'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('إلغاء'),
            ),
          ],
        ),
      ),
    );
  }
}
