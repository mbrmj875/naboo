import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../models/supplier_ap_models.dart';
import '../../../providers/auth_provider.dart';
import '../../../services/database_helper.dart';
import '../../../services/pricing/markup_pricing.dart';
import '../../../services/product_repository.dart';
import '../../../services/stock/purchase_costs_repository.dart';
import '../../../services/stock/purchase_list_repository.dart';
import '../../../theme/app_spacing.dart';
import '../../../theme/design_tokens.dart';
import '../../../utils/iraqi_currency_format.dart';
import '../../../utils/stock_qty_format.dart';
import '../../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import 'form_select_box.dart';

String _fmt(num v) => IraqiCurrencyFormat.formatIqd(v);

/// قسم «مصاريف القائمة» تحت الأصناف، وجدول الكلفة الواصلة ونسبة الربح.
class PurchaseCostsSection extends StatefulWidget {
  const PurchaseCostsSection({
    super.key,
    required this.list,
    required this.lines,
    required this.actor,
    required this.onChanged,
  });

  final PurchaseList list;
  final List<PurchaseLine> lines;
  final String actor;
  final Future<void> Function() onChanged;

  @override
  State<PurchaseCostsSection> createState() => _PurchaseCostsSectionState();
}

class _PurchaseCostsSectionState extends State<PurchaseCostsSection> {
  final _repo = PurchaseCostsRepository.instance;
  List<PurchaseCost> _costs = const [];
  final Map<int, double?> _savedMarkup = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PurchaseCostsSection old) {
    super.didUpdateWidget(old);
    if (old.lines != widget.lines || old.list != widget.list) _load();
  }

  Future<void> _load() async {
    final c = await _repo.costs(widget.list.globalId);
    final products = ProductRepository();
    for (final l in widget.lines) {
      final pid = l.productId;
      if (pid == null || _savedMarkup.containsKey(pid)) continue;
      try {
        _savedMarkup[pid] = await products.getMarkupPercent(pid);
      } catch (_) {
        _savedMarkup[pid] = null;
      }
    }
    if (!mounted) return;
    setState(() => _costs = c);
  }

  double get _goods =>
      widget.lines.fold<double>(0, (s, l) => s + l.qty * l.unitCost);
  double get _total => _costs.fold<double>(0, (s, c) => s + c.amount);

  bool get _isOwner {
    try {
      return context.read<AuthProvider>().isOwner;
    } catch (_) {
      return false;
    }
  }

  Future<void> _edit([PurchaseCost? existing]) async {
    final draft = widget.list.isDraft;
    if (existing != null && !draft) return _postedMenu(existing);
    final c = await showModalBottomSheet<PurchaseCost>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => _CostEditor(
        list: widget.list,
        lines: widget.lines,
        existing: existing,
      ),
    );
    if (c == null || !mounted) return;
    if (draft) {
      try {
        await _repo.saveDraftCost(c);
      } catch (e) {
        _snack(e is ArgumentError ? '${e.message}' : '$e');
        return;
      }
    } else {
      final p = await _repo.previewLate(c);
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${c.typeName} ${_fmt(c.amount)}'),
          content: Text(
            'القائمة مستلمة: يُضاف ${_fmt(p.capitalized)} إلى كلفة ما بقي من '
            'بضاعتها'
            '${p.expensed > 0 ? '، و${_fmt(p.expensed)} مصروف عادي لأن جزءاً منها بيع' : ''}.'
            '\nالدفع: ${c.payMode.label}.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حفظ'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      final r = await _repo.addLateCost(c, actor: widget.actor);
      if (!r.ok) {
        _snack(r.message);
        return;
      }
      _snack('حُفظ المصروف');
    }
    await widget.onChanged();
    await _load();
  }

  Future<void> _postedMenu(PurchaseCost c) async {
    if (!_isOwner) {
      _snack('تعديل مصروف بعد الاستلام وحذفه للمالك فقط.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('حذف «${c.typeName}» ${_fmt(c.amount)}'),
        content: Text(
          'يُطرح ما بقي منه من كلفة البضاعة، '
          '${switch (c.payMode) {
            CostPayMode.cash => 'ويعود المبلغ إلى الصندوق',
            CostPayMode.account =>
              'ويُنقص دين «${c.creditorName ?? 'المورد'}» بالمبلغ',
            CostPayMode.outside => 'ولا يمس الصندوق',
          }}. '
          'يبقى في السجل بعلامة «محذوف». للتعديل: احذفه ثم أضفه من جديد.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppSemanticColors.danger,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final r = await _repo.deletePostedCost(c.globalId, actor: widget.actor);
    _snack(r.ok ? 'حُذف المصروف' : r.message);
    await widget.onChanged();
    await _load();
  }

  Future<void> _deleteDraft(PurchaseCost c) async {
    await _repo.deleteDraftCost(c.globalId);
    await widget.onChanged();
    await _load();
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  /// نسبة الربح القديمة: المحفوظة للصنف، وإلا من البيع والشراء في السطر.
  double? _oldMarkup(PurchaseLine l) {
    final saved = l.productId == null ? null : _savedMarkup[l.productId];
    if (saved != null) return saved;
    final sell = l.sellPrice ?? 0;
    if (sell <= 0) return null;
    return MarkupPricing.markupFromPrices(l.unitCost, sell);
  }

  Future<void> _suggest(PurchaseLine l, int price) async {
    if (widget.list.isDraft) {
      l.sellPrice = price.toDouble();
      await PurchaseListRepository.instance.saveLines(
        widget.list.globalId,
        [l],
      );
    } else if (l.productId != null) {
      await ProductRepository().updateSellPrice(l.productId!, price.toDouble());
      l.sellPrice = price.toDouble();
    }
    _snack('سعر بيع «${l.name}» صار ${_fmt(price)}');
    await widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final sub = OilChangeFormTheme.secondaryText(context);
    final pre = _costs.where((c) => c.phase == 'pre').toList();
    final landed = PurchaseCostsRepository.landedUnitCosts(widget.lines, pre);
    final shares = PurchaseCostsRepository.sharesFils(widget.lines, _costs);
    final pct = _goods > 0 ? _total / _goods * 100 : 0.0;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: OilChangeFormTheme.fieldContainerDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'مصاريف القائمة',
                  style: TextStyle(
                    color: gold,
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
              ),
              if (_costs.isNotEmpty)
                Text(
                  '${_fmt(_total)} · ${MarkupPricing.format(pct)}٪ من البضاعة',
                  style: TextStyle(color: sub, fontSize: 12.5),
                ),
            ],
          ),
          if (_costs.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                'نقل، عمال تحميل وتنزيل، جمرك... تتوزع على الأصناف بقدر '
                'مبالغها فتصير كلفة كل صنف «كلفته الواصلة».',
                style: TextStyle(color: sub, fontSize: 12.5),
              ),
            ),
          for (final c in _costs)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              onTap: () => _edit(c),
              title: Text('${c.typeName}  ${_fmt(c.amount)}'),
              subtitle: Text(
                [
                  c.payMode == CostPayMode.account
                      ? 'على حساب ${c.creditorName ?? 'مورد'}'
                      : c.payMode.label,
                  if (c.excluded.isNotEmpty) 'مستثنى ${c.excluded.length} صنف',
                  if (c.phase == 'late')
                    'بعد الاستلام: ${_fmt(c.capitalized)} للكلفة'
                        '${c.expensed > 0 ? ' و${_fmt(c.expensed)} مصروف' : ''}',
                  if (c.status != 'posted' && !widget.list.isDraft)
                    'لم يكتمل',
                ].join(' · '),
                style: TextStyle(color: sub, fontSize: 12),
              ),
              trailing: widget.list.isDraft
                  ? IconButton(
                      tooltip: 'حذف المصروف',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => _deleteDraft(c),
                    )
                  : null,
            ),
          const SizedBox(height: AppSpacing.xs),
          OutlinedButton.icon(
            onPressed: widget.lines.isEmpty ? null : () => _edit(),
            icon: const Icon(Icons.add_rounded),
            label: const Text('إضافة مصروف'),
          ),
          if (_costs.isNotEmpty && widget.lines.isNotEmpty) ...[
            const Divider(height: AppSpacing.xl),
            Text(
              'الكلفة الواصلة ونسبة الربح',
              style: TextStyle(color: gold, fontWeight: FontWeight.w800),
            ),
            for (final l in widget.lines)
              _LandedRow(
                line: l,
                landed: widget.list.isDraft
                    ? (landed[l.globalId] ?? l.unitCost)
                    : l.unitCost +
                        (l.qty > 0
                            ? (shares[l.globalId] ?? 0) / 1000 / l.qty
                            : 0),
                oldMarkup: _oldMarkup(l),
                onSuggest: (p) => _suggest(l, p),
              ),
          ],
        ],
      ),
    );
  }
}

class _LandedRow extends StatelessWidget {
  const _LandedRow({
    required this.line,
    required this.landed,
    required this.oldMarkup,
    required this.onSuggest,
  });

  final PurchaseLine line;
  final double landed;
  final double? oldMarkup;
  final ValueChanged<int> onSuggest;

  @override
  Widget build(BuildContext context) {
    final sub = OilChangeFormTheme.secondaryText(context);
    final sell = line.sellPrice ?? 0;
    final markup = sell > 0 ? MarkupPricing.markupFromPrices(landed, sell) : null;
    final under = sell > 0 && sell < landed - 1e-6;
    final suggestion = oldMarkup == null
        ? null
        : MarkupPricing.sellFromMarkup(landed, oldMarkup!);
    final showSuggest =
        suggestion != null && (sell - suggestion).abs() > 1e-6;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  line.name,
                  maxLines: 2,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  'الشراء ${_fmt(line.unitCost)} ← الواصلة ${_fmt(landed)}'
                  ' لل${line.unitLabel}',
                  style: TextStyle(color: sub, fontSize: 12),
                ),
                if (sell > 0)
                  Text(
                    under
                        ? 'البيع ${_fmt(sell)} تحت الكلفة الواصلة'
                        : 'البيع ${_fmt(sell)} · ربح '
                            '${MarkupPricing.format(markup ?? 0)}٪',
                    style: TextStyle(
                      color: under ? AppSemanticColors.danger : sub,
                      fontSize: 12,
                      fontWeight: under ? FontWeight.w700 : FontWeight.w400,
                    ),
                  ),
              ],
            ),
          ),
          if (showSuggest)
            TextButton(
              onPressed: () => onSuggest(suggestion),
              child: Text(
                'اقترح ${_fmt(suggestion)}\n'
                'بربح ${MarkupPricing.format(oldMarkup!)}٪',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}

/// نافذة إضافة مصروف: النوع، والمبلغ، وطريقة الدفع، والدائن، والاستثناء.
class _CostEditor extends StatefulWidget {
  const _CostEditor({required this.list, required this.lines, this.existing});
  final PurchaseList list;
  final List<PurchaseLine> lines;
  final PurchaseCost? existing;

  @override
  State<_CostEditor> createState() => _CostEditorState();
}

class _CostEditorState extends State<_CostEditor> {
  List<String> _types = PurchaseCostsRepository.builtinTypes;
  List<Supplier> _suppliers = const [];
  late String _type;
  final _amount = TextEditingController();
  final _note = TextEditingController();
  final _newType = TextEditingController();
  CostPayMode _pay = CostPayMode.cash;
  int? _creditor;
  late Set<String> _excluded;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _type = e?.typeName ?? 'نقل';
    if (e != null) {
      _amount.text = IraqiCurrencyFormat.formatInt(e.amount);
      _note.text = e.note ?? '';
      _pay = e.payMode;
      _creditor = e.creditorSupplierId;
    }
    _excluded = {...?e?.excluded};
    _creditor ??= widget.list.supplierId;
    _load();
  }

  Future<void> _load() async {
    final t = await PurchaseCostsRepository.instance.typeNames();
    List<Supplier> s = const [];
    try {
      s = (await DatabaseHelper().getSupplierApSummaries())
          .map((e) => e.supplier)
          .where((x) => x.isActive)
          .toList();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _types = t;
      _suppliers = s;
      if (_creditor != null && !s.any((x) => x.id == _creditor)) {
        _creditor = null;
      }
    });
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    _newType.dispose();
    super.dispose();
  }

  Future<void> _addType() async {
    final n = _newType.text.trim();
    if (n.isEmpty) return;
    await PurchaseCostsRepository.instance.addType(n);
    _newType.clear();
    await _load();
    if (mounted) setState(() => _type = n);
  }

  void _save() {
    final amount = StockQtyFormat.parse(_amount.text) ?? 0;
    if (amount <= 0) {
      setState(() => _error = 'اكتب مبلغ المصروف');
      return;
    }
    if (_pay == CostPayMode.account && _creditor == null) {
      setState(() => _error = 'اختر المورد الدائن');
      return;
    }
    if (_excluded.length >= widget.lines.length) {
      setState(() => _error = 'اترك صنفاً واحداً على الأقل');
      return;
    }
    final creditorName = _suppliers
        .where((s) => s.id == _creditor)
        .map((s) => s.name)
        .firstOrNull;
    final e = widget.existing;
    Navigator.pop(
      context,
      PurchaseCost(
        globalId: e?.globalId,
        listGid: widget.list.globalId,
        typeName: _type,
        amount: amount,
        payMode: _pay,
        creditorSupplierId: _pay == CostPayMode.account ? _creditor : null,
        creditorName: _pay == CostPayMode.account ? creditorName : null,
        excluded: _excluded,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
        costDate: e?.costDate,
      ),
    );
  }

  static IconData _typeIcon(String t) => switch (t) {
        'نقل' => Icons.local_shipping_outlined,
        'عمال تحميل وتنزيل' => Icons.groups_2_outlined,
        'جمرك' => Icons.account_balance_outlined,
        'تخليص' => Icons.assignment_turned_in_outlined,
        'أخرى' => Icons.more_horiz_rounded,
        _ => Icons.sell_outlined,
      };

  static IconData _payIcon(CostPayMode m) => switch (m) {
        CostPayMode.cash => Icons.payments_outlined,
        CostPayMode.account => Icons.storefront_outlined,
        CostPayMode.outside => Icons.north_east_rounded,
      };

  static String _payHint(CostPayMode m) => switch (m) {
        CostPayMode.cash => 'يُخصم من صندوق اليوم',
        CostPayMode.account => 'يُسجَّل ديناً في كشف حساب المورد',
        CostPayMode.outside => 'لا يمس الصندوق، ويدخل في الكلفة',
      };

  Future<void> _askNewType() async {
    _newType.clear();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('نوع مصروف جديد'),
        content: TextField(
          controller: _newType,
          autofocus: true,
          decoration: OilChangeFormTheme.field(
            context: ctx,
            labelText: 'اسم النوع',
            hintText: 'مثل: تأمين، وزن، رسوم ميناء',
          ),
          onSubmitted: (_) => Navigator.pop(ctx, true),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('إضافة'),
          ),
        ],
      ),
    );
    if (ok == true) await _addType();
  }

  String get _itemsSummary {
    final n = widget.lines.length;
    final inc = n - _excluded.length;
    if (_excluded.isEmpty) return 'كل الأصناف ($n)';
    return '$inc من $n أصناف';
  }

  @override
  Widget build(BuildContext context) {
    final sub = OilChangeFormTheme.secondaryText(context);
    final gold = OilChangeFormTheme.goldOf(context);
    final creditorName = _suppliers
        .where((x) => x.id == _creditor)
        .map((x) => x.name)
        .firstOrNull;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                AppSpacing.lg, 0, AppSpacing.sm, AppSpacing.sm),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: gold.withValues(alpha: 0.14),
                      borderRadius: OilChangeFormTheme.radiusOf(context),
                    ),
                    child: Icon(Icons.receipt_long_outlined, color: gold),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.existing == null
                              ? 'إضافة مصروف'
                              : 'تعديل المصروف',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: OilChangeFormTheme.emphasisText(context),
                          ),
                        ),
                        Text(
                          'يتوزع على الأصناف بقدر مبالغها',
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, color: sub),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: gold.withValues(alpha: 0.25)),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.md),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _amount,
                      autofocus: widget.existing == null,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        IraqiCurrencyFormat.moneyInputFormatter(),
                      ],
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                      decoration: OilChangeFormTheme.field(
                        context: context,
                        labelText: 'المبلغ',
                        suffixIcon: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.md),
                          child: Text('د.ع',
                              style: TextStyle(color: sub, fontSize: 14)),
                        ),
                      ).copyWith(
                        suffixIconConstraints:
                            const BoxConstraints(minWidth: 0, minHeight: 0),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    FormSelectBox(
                      label: 'نوع المصروف',
                      icon: _typeIcon(_type),
                      value: _type,
                      options: [
                        for (final t in _types)
                          FormSelectOption(
                            label: t,
                            icon: _typeIcon(t),
                            selected: t == _type,
                            onTap: () => setState(() => _type = t),
                          ),
                        FormSelectOption(
                          label: 'نوع جديد…',
                          icon: Icons.add_rounded,
                          accent: true,
                          dividerBefore: true,
                          onTap: _askNewType,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    FormSelectBox(
                      label: 'طريقة الدفع',
                      icon: _payIcon(_pay),
                      value: _pay.label,
                      helper: _payHint(_pay),
                      options: [
                        for (final m in CostPayMode.values)
                          FormSelectOption(
                            label: m.label,
                            subtitle: _payHint(m),
                            icon: _payIcon(m),
                            selected: m == _pay,
                            onTap: () => setState(() => _pay = m),
                          ),
                      ],
                    ),
                    if (_pay == CostPayMode.account) ...[
                      const SizedBox(height: AppSpacing.md),
                      FormSelectBox(
                        label: 'المورد الدائن',
                        icon: Icons.person_outline_rounded,
                        value: creditorName ?? 'اختر المورد',
                        muted: creditorName == null,
                        options: [
                          for (final x in _suppliers)
                            FormSelectOption(
                              label: x.name,
                              icon: Icons.person_outline_rounded,
                              selected: x.id == _creditor,
                              onTap: () => setState(() => _creditor = x.id),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: AppSpacing.md),
                    FormSelectBox(
                      label: 'الأصناف المشمولة',
                      icon: Icons.inventory_2_outlined,
                      value: _itemsSummary,
                      checks: [
                        for (final l in widget.lines)
                          FormCheckOption(
                            label: l.name,
                            value: !_excluded.contains(l.globalId),
                            onChanged: (v) => setState(() {
                              if (v) {
                                _excluded.remove(l.globalId);
                              } else {
                                _excluded.add(l.globalId);
                              }
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    TextField(
                      controller: _note,
                      decoration: OilChangeFormTheme.field(
                        context: context,
                        labelText: 'ملاحظة (اختياري)',
                      ),
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.md),
                        child: Row(
                          children: [
                            const Icon(Icons.error_outline_rounded,
                                size: 18, color: AppSemanticColors.danger),
                            const SizedBox(width: AppSpacing.xs),
                            Expanded(
                              child: Text(
                                _error!,
                                style: const TextStyle(
                                  color: AppSemanticColors.danger,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg, AppSpacing.xs, AppSpacing.lg, AppSpacing.md),
              child: SizedBox(
                height: 52,
                child: FilledButton.icon(
                  onPressed: _save,
                  icon: const Icon(Icons.check_rounded),
                  label: Text(
                    widget.existing == null ? 'حفظ المصروف' : 'حفظ التعديل',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
