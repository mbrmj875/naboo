import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../models/product_variant_kind.dart';
import '../../../models/supplier_ap_models.dart';
import '../../../providers/auth_provider.dart';
import '../../../services/database_helper.dart';
import '../../../services/pricing/markup_pricing.dart';
import '../../../services/product_repository.dart';
import '../../../services/oil_product_grades_repository.dart';
import '../../../services/units/product_units.dart';
import '../../../services/stock/purchase_list_repository.dart';
import '../../../services/stock/purchase_product_draft.dart';
import '../add_product_screen.dart';
import 'purchase_costs_section.dart';
import 'form_select_box.dart';
import 'purchase_costs_report_screen.dart';
import 'purchase_list_printer.dart';
import '../../../services/stock/stock_engine.dart';
import '../../../theme/app_spacing.dart';
import '../../../theme/design_tokens.dart';
import '../../../utils/iraqi_currency_format.dart';
import '../../../utils/stock_qty_format.dart';
import '../../../verticals/oil_change/widgets/oil_change_form_theme.dart';

String _actorOf(BuildContext context) {
  try {
    return context.read<AuthProvider>().displayName;
  } catch (_) {
    return '';
  }
}

String _date(DateTime d) =>
    '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';

double _num(String raw) => StockQtyFormat.parse(raw) ?? 0;

double _money(String raw) =>
    IraqiCurrencyFormat.parseIqdInt(raw.replaceAll('د.ع', '')).toDouble();

String _moneyText(num v) => v <= 0 ? '' : IraqiCurrencyFormat.formatInt(v);

/// إعداد ق-22: تاريخ القائمة تلقائي بيوم الفتح أو يدوي.
abstract final class PurchaseListSettings {
  static const _manualDateKey = 'purchase_list_manual_date';

  static Future<bool> manualDate() async {
    try {
      final p = await SharedPreferences.getInstance();
      return p.getBool(_manualDateKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> setManualDate(bool v) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_manualDateKey, v);
    } catch (_) {}
  }
}

/// غلاف الشاشات: ثيم بطاقة الغيار + ألوان «إعدادات شاشة البيع».
class _Themed extends StatelessWidget {
  const _Themed({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Theme(
    data: OilChangeFormTheme.wrap(context, Theme.of(context)),
    child: child,
  );
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.list);
  final PurchaseList list;

  @override
  Widget build(BuildContext context) {
    final (text, color) = list.isDraft
        ? ('مسودة', OilChangeFormTheme.goldOf(context))
        : list.needsFinish
        ? ('ينقصها فاتورة المورد', AppSemanticColors.warning)
        : ('مستلمة', AppSemanticColors.success);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: OilChangeFormTheme.radiusOf(context),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// «قوائم المشتريات»
// ═══════════════════════════════════════════════════════════════════════════

class PurchaseListsScreen extends StatefulWidget {
  const PurchaseListsScreen({super.key, this.supplierId});

  /// من صفحة المورد: قوائمه فقط.
  final int? supplierId;

  @override
  State<PurchaseListsScreen> createState() => _PurchaseListsScreenState();
}

class _PurchaseListsScreenState extends State<PurchaseListsScreen> {
  final _repo = PurchaseListRepository.instance;
  List<PurchaseList>? _lists;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final l = await _repo.listAll(supplierId: widget.supplierId);
    if (mounted) setState(() => _lists = l);
  }

  Future<void> _newList() async {
    final created = await showModalBottomSheet<PurchaseList>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) =>
          _Themed(child: _NewListSheet(supplierId: widget.supplierId)),
    );
    if (created == null || !mounted) return;
    await _open(created);
  }

  Future<void> _open(PurchaseList l) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PurchaseListScreen(listGlobalId: l.globalId),
      ),
    );
    await _load();
  }

  Future<void> _toggleDateSetting() async {
    final manual = await PurchaseListSettings.manualDate();
    await PurchaseListSettings.setManualDate(!manual);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          !manual
              ? 'تاريخ القائمة يُكتب يدوياً'
              : 'تاريخ القائمة تلقائي بيوم فتحها',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lists = _lists;
    return _Themed(
      child: Scaffold(
        appBar: OilChangeFormTheme.appBar(
          context: context,
          title: 'قوائم المشتريات',
          actions: [
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'costs') {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const PurchaseCostsReportScreen(),
                    ),
                  );
                  return;
                }
                _toggleDateSetting();
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'costs',
                  child: Text('تقرير مصاريف الشراء'),
                ),
                PopupMenuItem(
                  value: 'date',
                  child: Text('تاريخ القائمة: تلقائي / يدوي'),
                ),
              ],
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _newList,
          icon: const Icon(Icons.add_shopping_cart_rounded),
          label: const Text('قائمة جديدة'),
        ),
        body: lists == null
            ? const Center(child: CircularProgressIndicator())
            : lists.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: Text(
                    'لا قوائم بعد. كل مرة تشتري افتح «قائمة جديدة»، '
                    'اكتب المورد ثم أضف الأصناف.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: OilChangeFormTheme.secondaryText(context),
                    ),
                  ),
                ),
              )
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.md,
                    AppSpacing.lg,
                    96,
                  ),
                  itemCount: lists.length,
                  separatorBuilder: (_, __) =>
                      const SizedBox(height: AppSpacing.sm),
                  itemBuilder: (_, i) =>
                      _ListCard(list: lists[i], onTap: () => _open(lists[i])),
                ),
              ),
      ),
    );
  }
}

class _ListCard extends StatelessWidget {
  const _ListCard({required this.list, required this.onTap});
  final PurchaseList list;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    return Material(
      color: Theme.of(context).cardTheme.color ?? Theme.of(context).cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: OilChangeFormTheme.radiusOf(context),
        side: BorderSide(color: gold.withValues(alpha: 0.35)),
      ),
      child: InkWell(
        borderRadius: OilChangeFormTheme.radiusOf(context),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            children: [
              Icon(Icons.receipt_long_rounded, color: gold),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      list.supplierName.isEmpty
                          ? 'بلا مورد'
                          : list.supplierName,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: OilChangeFormTheme.emphasisText(context),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_date(list.listDate)} · ${list.lineCount} صنف · '
                      '${list.place.label}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: OilChangeFormTheme.secondaryText(context),
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    IraqiCurrencyFormat.formatIqd(list.total),
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: OilChangeFormTheme.emphasisText(context),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  _StatusChip(list),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── قائمة جديدة ────────────────────────────────────────────────────────────

class _NewListSheet extends StatefulWidget {
  const _NewListSheet({this.supplierId});
  final int? supplierId;

  @override
  State<_NewListSheet> createState() => _NewListSheetState();
}

class _NewListSheetState extends State<_NewListSheet> {
  List<Supplier> _suppliers = const [];
  Supplier? _supplier;
  bool _newSupplier = false;
  final _newSupplierName = TextEditingController();
  final _theirRef = TextEditingController();
  DateTime _date = DateTime.now();
  bool _manualDate = false;
  StockPlace _place = StockPlace.store;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final manual = await PurchaseListSettings.manualDate();
    List<Supplier> sups = const [];
    try {
      final s = await DatabaseHelper().getSupplierApSummaries();
      sups = s.map((e) => e.supplier).where((s) => s.isActive).toList();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _manualDate = manual;
      _suppliers = sups;
      _newSupplier = sups.isEmpty;
      if (widget.supplierId != null) {
        final m = sups.where((s) => s.id == widget.supplierId);
        if (m.isNotEmpty) _supplier = m.first;
      }
    });
  }

  @override
  void dispose() {
    _newSupplierName.dispose();
    _theirRef.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now(),
    );
    if (d != null) setState(() => _date = d);
  }

  Future<void> _open() async {
    if (_busy) return;
    int? sid;
    String sname;
    if (_newSupplier) {
      sname = _newSupplierName.text.trim();
      if (sname.isEmpty) {
        _snack('اكتب اسم المورد');
        return;
      }
    } else {
      if (_supplier == null) {
        _snack('اختر المورد');
        return;
      }
      sid = _supplier!.id;
      sname = _supplier!.name;
    }
    setState(() => _busy = true);
    try {
      if (_newSupplier) {
        sid = await DatabaseHelper().insertSupplier(name: sname);
      }
      final l = await PurchaseListRepository.instance.createDraft(
        supplierId: sid,
        supplierName: sname,
        listDate: _date,
        place: _place,
        theirRef: _theirRef.text,
        createdBy: _actorOf(context),
      );
      if (mounted) Navigator.of(context).pop(l);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        _snack('تعذّر فتح القائمة: $e');
      }
    }
  }

  void _snack(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  String _fmtDate(DateTime d) =>
      '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final sub = OilChangeFormTheme.secondaryText(context);
    return FormSheetFrame(
      icon: Icons.add_shopping_cart_rounded,
      title: 'قائمة مشتريات جديدة',
      subtitle: 'المورد ومكان دخول البضاعة، ثم تضيف الأصناف',
      primaryLabel: 'فتح القائمة',
      primaryIcon: Icons.arrow_forward_rounded,
      busy: _busy,
      onPrimary: _open,
      children: [
        if (!_newSupplier)
          FormSelectBox(
            label: 'المورد',
            icon: Icons.local_shipping_outlined,
            value: _supplier?.name ?? 'اختر المورد',
            muted: _supplier == null,
            options: [
              for (final x in _suppliers)
                FormSelectOption(
                  label: x.name,
                  icon: Icons.person_outline_rounded,
                  selected: x.id == _supplier?.id,
                  onTap: () => setState(() => _supplier = x),
                ),
              FormSelectOption(
                label: 'مورد جديد…',
                icon: Icons.person_add_alt_1_rounded,
                accent: true,
                dividerBefore: _suppliers.isNotEmpty,
                onTap: () => setState(() => _newSupplier = true),
              ),
            ],
          )
        else
          TextField(
            controller: _newSupplierName,
            autofocus: true,
            decoration: OilChangeFormTheme.field(
              context: context,
              labelText: 'اسم المورد الجديد',
              prefixIcon: Icon(Icons.person_add_alt_1_rounded,
                  color: OilChangeFormTheme.goldOf(context)),
              suffixIcon: _suppliers.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'من الموردين',
                      onPressed: () => setState(() => _newSupplier = false),
                      icon: Icon(Icons.list_rounded, color: sub),
                    ),
            ),
          ),
        const SizedBox(height: AppSpacing.md),
        FormSelectBox(
          label: 'تدخل البضاعة إلى',
          icon: _place == StockPlace.store
              ? Icons.warehouse_outlined
              : Icons.storefront_outlined,
          value: _place.label,
          options: [
            FormSelectOption(
              label: StockPlace.store.label,
              subtitle: 'تُخزَّن، وتنقلها للمحل حين تحتاج',
              icon: Icons.warehouse_outlined,
              selected: _place == StockPlace.store,
              onTap: () => setState(() => _place = StockPlace.store),
            ),
            FormSelectOption(
              label: StockPlace.shop.label,
              subtitle: 'تصير جاهزة للبيع مباشرة',
              icon: Icons.storefront_outlined,
              selected: _place == StockPlace.shop,
              onTap: () => setState(() => _place = StockPlace.shop),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        FormSelectBox(
          label: 'التاريخ',
          icon: Icons.event_outlined,
          value: _fmtDate(_date),
          helper: _manualDate ? null : 'تلقائي بيوم فتح القائمة',
          trailingIcon:
              _manualDate ? Icons.calendar_month_rounded : Icons.lock_outline,
          onTap: _manualDate ? _pickDate : () {},
        ),
        const SizedBox(height: AppSpacing.md),
        TextField(
          controller: _theirRef,
          decoration: OilChangeFormTheme.field(
            context: context,
            labelText: 'رقم فاتورة المورد (اختياري)',
            prefixIcon: Icon(Icons.tag_rounded,
                color: OilChangeFormTheme.goldOf(context)),
          ),
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// القائمة
// ═══════════════════════════════════════════════════════════════════════════

class PurchaseListScreen extends StatefulWidget {
  const PurchaseListScreen({super.key, required this.listGlobalId});
  final String listGlobalId;

  @override
  State<PurchaseListScreen> createState() => _PurchaseListScreenState();
}

class _PurchaseListScreenState extends State<PurchaseListScreen> {
  final _repo = PurchaseListRepository.instance;
  PurchaseList? _list;
  List<PurchaseLine> _lines = const [];
  final _paid = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _paid.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final l = await _repo.getList(widget.listGlobalId);
    final lines = await _repo.lines(widget.listGlobalId);
    if (!mounted) return;
    setState(() {
      _list = l;
      _lines = lines;
      if (l != null && _paid.text.isEmpty)
        _paid.text = _moneyText(l.paidAmount);
    });
  }

  Future<void> _addItem({PurchaseLine? edit}) async {
    final l = _list;
    if (l == null || !l.isDraft) return;
    final d = edit?.productDraft;
    if (edit != null && d != null) {
      // سطر صنف جديد كُتب في «إضافة منتج»: يُعاد فتحها بما فيه.
      final replace = d.isFluid
          ? [
              for (final x in _lines)
                if (x.productId == null &&
                    x.isFluid &&
                    x.familyKey == edit.familyKey)
                  x.globalId,
            ]
          : [edit.globalId];
      final another = await openPurchaseProductScreen(
        context,
        list: l,
        existing: _lines,
        draft: d,
        replace: replace,
      );
      await _load();
      if (another == true && mounted) await _addItem();
      return;
    }
    // «حفظ وإضافة صنف آخر» يرجع true: نحدّث الجدول ونفتح صفحة فارغة،
    // فيرى صاحب المحل كل سطر حفظه حين يرجع للقائمة.
    var another = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => PurchaseLineEditorScreen(
          list: l,
          existing: _lines,
          editFamilyKey: edit != null && edit.isFluid ? edit.familyKey : null,
          editLine: edit != null && !edit.isFluid ? edit : null,
        ),
      ),
    );
    await _load();
    while (another == true && mounted) {
      another = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) => PurchaseLineEditorScreen(list: l, existing: _lines),
        ),
      );
      await _load();
    }
  }

  Future<void> _lineMenu(PurchaseLine line) async {
    if (!(_list?.isDraft ?? false)) return;
    final a = await showModalBottomSheet<String>(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_rounded),
              title: const Text('تعديل'),
              onTap: () => Navigator.pop(context, 'edit'),
            ),
            ListTile(
              leading: const Icon(
                Icons.delete_outline,
                color: AppSemanticColors.danger,
              ),
              title: const Text('حذف من القائمة'),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (a == 'edit') {
      await _addItem(edit: line);
    } else if (a == 'delete') {
      await _repo.deleteLines(widget.listGlobalId, [line.globalId]);
      await _load();
    }
  }

  Future<void> _setPay(PurchasePayMode m) async {
    await _repo.updateHeader(widget.listGlobalId, payMode: m);
    await _load();
  }

  Future<void> _receive() async {
    final l = _list;
    if (l == null || _busy) return;
    if (l.isDraft && l.payMode == PurchasePayMode.part) {
      await _repo.updateHeader(
        widget.listGlobalId,
        paidAmount: _money(_paid.text),
      );
    }
    final newCount = _lines.where((x) => x.productId == null).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.isDraft ? 'حفظ واستلام' : 'إكمال فاتورة المورد'),
        content: Text(
          l.isDraft
              ? 'تدخل ${_lines.length} صنف إلى «${l.place.label}» بمجموع '
                    '${IraqiCurrencyFormat.formatIqd(l.total)}'
                    '${newCount > 0 ? '، ويُنشأ $newCount صنف جديد' : ''}. '
                    'الدفع: ${l.payMode.label}.'
                    '${l.costsTotal > 0 ? ' ومصاريف ${IraqiCurrencyFormat.formatIqd(l.costsTotal)} تدخل كلفة الأصناف.' : ''}'
                    ' بعد الحفظ لا تُعدّل القائمة.'
              : 'تُكتب فاتورة المورد والدفع الناقصان.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final res = await _repo.receive(
      widget.listGlobalId,
      actor: _actorOf(context),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(res.ok ? 'استُلمت القائمة' : res.message)),
    );
    await _load();
  }

  Future<void> _deleteDraft() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف المسودة'),
        content: const Text('تُحذف القائمة وسطورها. لا رصيد ولا صنف يتغير.'),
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
    await _repo.deleteDraft(widget.listGlobalId);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l = _list;
    return _Themed(
      child: Scaffold(
        appBar: OilChangeFormTheme.appBar(
          context: context,
          title: l == null
              ? 'قائمة مشتريات'
              : (l.supplierName.trim().isEmpty ? 'قائمة مشتريات' : l.supplierName),
          actions: [
            if (l != null) Center(child: _StatusChip(l)),
            if (l != null && _lines.isNotEmpty)
              IconButton(
                tooltip: 'طباعة القائمة',
                onPressed: () =>
                    PurchaseListPrinter.printList(widget.listGlobalId),
                icon: const Icon(Icons.print_outlined),
              ),
            if (l?.isDraft ?? false)
              IconButton(
                tooltip: 'حذف المسودة',
                onPressed: _deleteDraft,
                icon: const Icon(Icons.delete_outline),
              ),
            const SizedBox(width: AppSpacing.sm),
          ],
        ),
        bottomNavigationBar: l == null ? null : _bottomBar(l),
        body: l == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.xl,
                ),
                children: [
                  const FormSectionTitle(
                    'الأصناف',
                    icon: Icons.inventory_2_outlined,
                  ),
                  if (_lines.isNotEmpty) ...[
                    _LinesTable(
                      lines: _lines,
                      onTap: l.isDraft ? _lineMenu : null,
                    ),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  if (l.isDraft) ...[
                    SizedBox(
                      height: 52,
                      child: OutlinedButton.icon(
                        onPressed: () => _addItem(),
                        icon: const Icon(Icons.add_rounded),
                        label: const Text('إضافة صنف'),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  _TotalsBox(list: l, lines: _lines),
                  const SizedBox(height: AppSpacing.xl),
                  PurchaseCostsSection(
                    list: l,
                    lines: _lines,
                    actor: _actorOf(context),
                    onChanged: _load,
                  ),
                  if (l.isDraft) ...[
                    const SizedBox(height: AppSpacing.xl),
                    const FormSectionTitle(
                      'الدفع',
                      icon: Icons.payments_outlined,
                    ),
                    FormSelectBox(
                      label: 'طريقة الدفع',
                      icon: _payIcon(l.payMode),
                      value: l.payMode.label,
                      helper: _payHint(l.payMode),
                      options: [
                        for (final m in PurchasePayMode.values)
                          FormSelectOption(
                            label: m.label,
                            subtitle: _payHint(m),
                            icon: _payIcon(m),
                            selected: l.payMode == m,
                            onTap: () => _setPay(m),
                          ),
                      ],
                    ),
                    if (l.payMode == PurchasePayMode.part) ...[
                      const SizedBox(height: AppSpacing.md),
                      TextField(
                        controller: _paid,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          IraqiCurrencyFormat.moneyInputFormatter(),
                        ],
                        decoration: OilChangeFormTheme.field(
                          context: context,
                          labelText: 'المدفوع نقداً الآن',
                          helperText: 'الباقي دين على حساب المورد',
                          prefixIcon: const Icon(Icons.payments_outlined),
                        ),
                      ),
                    ],
                    if (l.supplierId == null)
                      const Padding(
                        padding: EdgeInsets.only(top: AppSpacing.md),
                        child: Row(
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                              color: AppSemanticColors.warning,
                            ),
                            SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: Text(
                                'قائمة بلا مورد: تدخل البضاعة بلا فاتورة مورد.',
                                style: TextStyle(
                                  color: AppSemanticColors.warning,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ] else if (!l.needsFinish) ...[
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      'استُلمت إلى «${l.place.label}». للتصحيح: إذن صادر '
                      '(إرجاع للمورد) لا تعديل القائمة.',
                      style: TextStyle(
                        color: OilChangeFormTheme.secondaryText(context),
                      ),
                    ),
                  ],
                ],
              ),
      ),
    );
  }

  static IconData _payIcon(PurchasePayMode m) => switch (m) {
        PurchasePayMode.cash => Icons.payments_outlined,
        PurchasePayMode.debt => Icons.account_balance_wallet_outlined,
        PurchasePayMode.part => Icons.call_split_rounded,
      };

  static String _payHint(PurchasePayMode m) => switch (m) {
        PurchasePayMode.cash => 'يُدفع المبلغ كله الآن من الصندوق',
        PurchasePayMode.debt => 'يُسجَّل المبلغ كله ديناً في حساب المورد',
        PurchasePayMode.part => 'تدفع جزءاً الآن، والباقي دين على المورد',
      };

  /// زر الحفظ ثابت أسفل الشاشة، فلا يضيع تحت الأقسام.
  Widget? _bottomBar(PurchaseList l) {
    if (!l.isDraft && !l.needsFinish) return null;
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(
          top: BorderSide(
            color: OilChangeFormTheme.goldOf(context).withValues(alpha: 0.25),
          ),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: SafeArea(
        top: false,
        child: l.isDraft
            ? FormPrimaryButton(
                label: 'حفظ واستلام',
                icon: Icons.inventory_rounded,
                busy: _busy,
                onPressed: _busy || _lines.isEmpty ? null : _receive,
              )
            : FormPrimaryButton(
                label: l.costsPending > 0
                    ? 'إكمال فاتورة المورد والمصاريف'
                    : 'إكمال فاتورة المورد',
                icon: Icons.receipt_rounded,
                busy: _busy,
                onPressed: _busy ? null : _receive,
              ),
      ),
    );
  }
}

/// جدول السطور: الزيت مجمّع تحت اسم عائلته (ق-27، البند 5).
class _LinesTable extends StatelessWidget {
  const _LinesTable({required this.lines, this.onTap});
  final List<PurchaseLine> lines;
  final ValueChanged<PurchaseLine>? onTap;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final head = TextStyle(
      color: gold,
      fontWeight: FontWeight.w800,
      fontSize: 12.5,
    );
    final rows = <Widget>[];
    final seenFamilies = <String>{};

    Widget row({
      required Widget name,
      required String qty,
      required String price,
      required String total,
      VoidCallback? tap,
      bool bold = false,
      double indent = 0,
    }) {
      final st = TextStyle(
        fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
        color: OilChangeFormTheme.emphasisText(context),
        fontSize: 13,
      );
      return InkWell(
        onTap: tap,
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: AppSpacing.md + indent,
            end: AppSpacing.md,
            top: AppSpacing.sm,
            bottom: AppSpacing.sm,
          ),
          child: Row(
            children: [
              Expanded(flex: 5, child: name),
              Expanded(flex: 3, child: Text(qty, style: st)),
              Expanded(flex: 3, child: Text(price, style: st)),
              Expanded(
                flex: 3,
                child: Text(total, style: st, textAlign: TextAlign.end),
              ),
            ],
          ),
        ),
      );
    }

    Widget nameCell(PurchaseLine l, {bool bold = false, String? text}) => Row(
      children: [
        Flexible(
          child: Text(
            text ?? l.name,
            style: TextStyle(
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              color: OilChangeFormTheme.emphasisText(context),
              fontSize: 13,
            ),
          ),
        ),
        if (l.productId == null) ...[
          const SizedBox(width: AppSpacing.xs),
          _NewBadge(catalog: l.catalogId != null),
        ],
      ],
    );

    void divider() =>
        rows.add(Divider(height: 1, color: gold.withValues(alpha: 0.15)));

    for (final l in lines) {
      if (l.isFluid) {
        if (!seenFamilies.add(l.familyKey)) continue;
        final fam = lines.where((x) => x.isFluid && x.familyKey == l.familyKey);
        final sum = fam.fold<double>(0, (a, x) => a + x.lineTotal);
        final liters = fam.fold<double>(0, (a, x) => a + x.qty);
        if (rows.isNotEmpty) divider();
        rows.add(
          row(
            name: nameCell(l, bold: true, text: l.familyName ?? l.name),
            qty: '${StockQtyFormat.format(liters)} لتر',
            price: '',
            total: IraqiCurrencyFormat.formatInt(sum),
            bold: true,
            tap: onTap == null ? null : () => onTap!(l),
          ),
        );
        for (final g in fam) {
          rows.add(
            row(
              name: nameCell(g, text: g.viscosity ?? g.name),
              qty: StockQtyFormat.format(g.qty),
              price: IraqiCurrencyFormat.formatInt(g.unitCost),
              total: IraqiCurrencyFormat.formatInt(g.lineTotal),
              indent: AppSpacing.lg,
              tap: onTap == null ? null : () => onTap!(g),
            ),
          );
        }
        continue;
      }
      if (rows.isNotEmpty) divider();
      rows.add(
        row(
          name: nameCell(l),
          qty: '${StockQtyFormat.format(l.enteredQty)} ${l.enteredUnit}',
          price: IraqiCurrencyFormat.formatInt(l.enteredCost),
          total: IraqiCurrencyFormat.formatInt(l.lineTotal),
          tap: onTap == null ? null : () => onTap!(l),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color ?? Theme.of(context).cardColor,
        borderRadius: OilChangeFormTheme.radiusOf(context),
        border: Border.all(color: gold.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              children: [
                Expanded(flex: 5, child: Text('الصنف', style: head)),
                Expanded(flex: 3, child: Text('الكمية', style: head)),
                Expanded(flex: 3, child: Text('سعر الشراء', style: head)),
                Expanded(
                  flex: 3,
                  child: Text('المجموع', style: head, textAlign: TextAlign.end),
                ),
              ],
            ),
          ),
          Container(height: 1, color: gold.withValues(alpha: 0.5)),
          ...rows,
        ],
      ),
    );
  }
}

class _NewBadge extends StatelessWidget {
  const _NewBadge({this.catalog = false});
  final bool catalog;

  @override
  Widget build(BuildContext context) {
    final c = AppSemanticColors.success;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.14),
        borderRadius: OilChangeFormTheme.radiusOf(context),
      ),
      child: Text(
        catalog ? 'من الكتالوج' : 'جديد',
        style: TextStyle(color: c, fontSize: 10.5, fontWeight: FontWeight.w800),
      ),
    );
  }
}

class _TotalsBox extends StatelessWidget {
  const _TotalsBox({required this.list, required this.lines});
  final PurchaseList list;
  final List<PurchaseLine> lines;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: OilChangeFormTheme.fieldContainerDecoration(context),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${_date(list.listDate)} · ${lines.length} سطر',
              style: TextStyle(
                color: OilChangeFormTheme.secondaryText(context),
              ),
            ),
          ),
          Text(
            'الإجمالي  ',
            style: TextStyle(color: gold, fontWeight: FontWeight.w700),
          ),
          Text(
            IraqiCurrencyFormat.formatIqd(list.total),
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w900,
              color: OilChangeFormTheme.emphasisText(context),
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// «إضافة صنف» إلى القائمة
// ═══════════════════════════════════════════════════════════════════════════

/// صف لزوجة/درجة في شجرة العائلة.
class _GradeRow {
  _GradeRow({
    this.productId,
    String viscosity = '',
    double qty = 0,
    double cost = 0,
    double sell = 0,
    this.balance,
    this.avgCost,
    this.lineGid,
    this.catalogId,
    this.savedMarkup,
  }) : markup = TextEditingController(
         text: savedMarkup == null ? '' : MarkupPricing.format(savedMarkup),
       ),
       viscosity = TextEditingController(text: viscosity),
       qty = TextEditingController(
         text: qty > 0 ? StockQtyFormat.format(qty) : '',
       ),
       cost = TextEditingController(text: _moneyText(cost)),
       sell = TextEditingController(text: _moneyText(sell));

  final int? productId;
  final TextEditingController viscosity;
  final TextEditingController qty;
  final TextEditingController cost;
  final TextEditingController sell;
  final double? balance;
  final double? avgCost;
  final String? lineGid;
  final int? catalogId;

  /// نسبة الربح المحفوظة للزوجة (1-أ)، و[markup] ما في الحقل الآن.
  final double? savedMarkup;
  final TextEditingController markup;
  bool _applying = false;

  void _set(TextEditingController c, String v) {
    if (c.text == v) return;
    _applying = true;
    c.text = v;
    _applying = false;
  }

  void onCost() {
    if (_applying) return;
    final p = MarkupPricing.parsePercent(markup.text);
    if (p == null) return onSell();
    final v = MarkupPricing.sellFromMarkup(_money(cost.text), p);
    if (v != null) _set(sell, _moneyText(v));
  }

  void onMarkup() {
    if (_applying) return;
    final p = MarkupPricing.parsePercent(markup.text);
    final v = p == null ? null : MarkupPricing.sellFromMarkup(_money(cost.text), p);
    if (v != null) _set(sell, _moneyText(v));
  }

  void onSell() {
    if (_applying) return;
    final sv = _money(sell.text);
    final m = MarkupPricing.markupFromPrices(_money(cost.text), sv);
    if (m != null && m >= 0 && sv > 0) _set(markup, MarkupPricing.format(m));
  }

  void dispose() {
    markup.dispose();
    viscosity.dispose();
    qty.dispose();
    cost.dispose();
    sell.dispose();
  }
}

/// يفتح شاشة «إضافة منتج» الكاملة لصنف جديد في القائمة. الشاشة لا تنشئ
/// المنتج: ترجع مسودة تُحفظ أسطراً بشارة «جديد»، ويُنشأ المنتج عند الاستلام.
/// [replace] أسطر المسودة نفسها عند تعديلها. يعيد null إن أُلغيت الشاشة، وإلا
/// true إن طلب صاحب المحل «حفظ وإضافة صنف آخر».
Future<bool?> openPurchaseProductScreen(
  BuildContext context, {
  required PurchaseList list,
  required List<PurchaseLine> existing,
  int stockType = 0,
  String? name,
  PurchaseProductDraft? draft,
  List<String> replace = const [],
}) async {
  final res = await Navigator.of(context)
      .push<({PurchaseProductDraft draft, bool another})>(
    MaterialPageRoute(
      builder: (_) => AddProductScreen(
        forPurchase: true,
        purchaseDraft: draft,
        purchaseStockType: stockType,
        purchaseName: name,
      ),
    ),
  );
  if (res == null || !context.mounted) return null;
  final lines = res.draft.toLines();
  if (lines.isEmpty) return null;
  var toRemove = [...replace];
  // عائلة جديدة بالاسم نفسه سبق أن كُتبت في القائمة: يُسأل قبل استبدالها.
  final others = existing.where(
    (l) =>
        l.productId == null &&
        !replace.contains(l.globalId) &&
        (res.draft.isFluid
            ? l.isFluid && l.familyKey == lines.first.familyKey
            : !l.isFluid &&
                  l.name.trim().toLowerCase() ==
                      lines.first.name.trim().toLowerCase()),
  );
  if (others.isNotEmpty) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('موجود في القائمة'),
        content: Text(
          '«${res.draft.isFluid ? res.draft.familyName : lines.first.name}» '
          'جديد في القائمة من قبل. تستبدل سطره القديم بما كتبته الآن؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('استبدال'),
          ),
        ],
      ),
    );
    if (ok != true) return null;
    toRemove = [...toRemove, ...others.map((l) => l.globalId)];
  }
  final repo = PurchaseListRepository.instance;
  if (toRemove.isNotEmpty) await repo.deleteLines(list.globalId, toRemove);
  await repo.saveLines(list.globalId, lines);
  return res.another;
}

class PurchaseLineEditorScreen extends StatefulWidget {
  const PurchaseLineEditorScreen({
    super.key,
    required this.list,
    required this.existing,
    this.editLine,
    this.editFamilyKey,
  });

  final PurchaseList list;
  final List<PurchaseLine> existing;
  final PurchaseLine? editLine;
  final String? editFamilyKey;

  @override
  State<PurchaseLineEditorScreen> createState() =>
      _PurchaseLineEditorScreenState();
}

enum _Mode { search, product, family }

class _PurchaseLineEditorScreenState extends State<PurchaseLineEditorScreen> {
  final _repo = PurchaseListRepository.instance;
  final _search = TextEditingController();
  Timer? _debounce;
  List<PurchasePickHit> _hits = const [];
  _Mode _mode = _Mode.search;

  // صنف عادي
  int? _productId;
  String? _lineGid;
  final _name = TextEditingController();
  final _barcode = TextEditingController();
  final _qty = TextEditingController();
  final _cost = TextEditingController();
  final _sell = TextEditingController();
  /// نسبة الربح المحفوظة للصنف (1-أ): تغيّر الشراء يعيد البيع منها.
  final _markup = TextEditingController();
  double? _savedMarkup;
  bool _applyingMarkup = false;
  int _baseKind = 0;
  ({double shop, double store, double avgCost, bool track})? _bal;

  /// و4: وحدات الصنف الكبرى، والمختارة للشراء (null = الأساسية).
  List<UnitDef> _units = const [];
  UnitDef? _unit;
  double get _factor => _unit?.factor ?? 1;

  /// كلفة الوحدة الأساسية من حقل الشراء المكتوب بالوحدة المختارة.
  double get _baseCost => _money(_cost.text) / _factor;

  // عائلة زيت/هيدروليك
  int? _familyParentId;
  int _familyKind = ProductVariantKind.oilFamily;
  final _familyName = TextEditingController();
  final List<_GradeRow> _grades = [];

  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final e = widget.editLine;
    if (e != null) {
      _fillProduct(
        productId: e.productId,
        name: e.name,
        barcode: e.barcode,
        cost: e.unitCost,
        sell: e.sellPrice ?? 0,
        qty: e.qty,
        baseKind: e.stockBaseKind,
        lineGid: e.globalId,
        line: e,
      );
    } else if (widget.editFamilyKey != null) {
      final fam = widget.existing
          .where((x) => x.isFluid && x.familyKey == widget.editFamilyKey)
          .toList();
      if (fam.isNotEmpty) {
        unawaited(
          _openFamily(
            parentId: fam.first.familyParentId,
            name: fam.first.familyName ?? fam.first.name,
            kind: fam.first.familyKind,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    for (final c in [
      _search,
      _name,
      _barcode,
      _qty,
      _cost,
      _sell,
      _markup,
      _familyName,
    ]) {
      c.dispose();
    }
    for (final g in _grades) {
      g.dispose();
    }
    super.dispose();
  }

  bool get _isOilMode => _familyKind == ProductVariantKind.oilFamily;

  void _setPriceText(TextEditingController c, String v) {
    if (c.text == v) return;
    _applyingMarkup = true;
    c.text = v;
    _applyingMarkup = false;
  }

  /// تغيّر الشراء والنسبة مكتوبة: البيع من النسبة لأقرب 250 للأعلى.
  void _onCostTyped(String _) {
    if (_applyingMarkup) return;
    final p = MarkupPricing.parsePercent(_markup.text);
    if (p == null) {
      _onSellTyped('');
      setState(() {});
      return;
    }
    final sell = MarkupPricing.sellFromMarkup(_baseCost, p);
    if (sell != null) _setPriceText(_sell, _moneyText(sell));
    setState(() {});
  }

  void _onMarkupTyped(String _) {
    if (_applyingMarkup) return;
    final p = MarkupPricing.parsePercent(_markup.text);
    final sell =
        p == null ? null : MarkupPricing.sellFromMarkup(_baseCost, p);
    if (sell != null) _setPriceText(_sell, _moneyText(sell));
    setState(() {});
  }

  void _onSellTyped(String _) {
    if (_applyingMarkup) return;
    final sell = _money(_sell.text);
    final m = MarkupPricing.markupFromPrices(_baseCost, sell);
    if (m != null && m >= 0 && sell > 0) {
      _setPriceText(_markup, MarkupPricing.format(m));
    }
  }

  void _onSearch(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      final h = await _repo.search(q);
      if (mounted) setState(() => _hits = h);
    });
  }

  void _fillProduct({
    int? productId,
    required String name,
    String? barcode,
    double cost = 0,
    double sell = 0,
    double qty = 0,
    int baseKind = 0,
    String? lineGid,
    PurchaseLine? line,
  }) {
    _productId = productId;
    _lineGid = lineGid;
    _name.text = name;
    _barcode.text = barcode ?? '';
    _cost.text = _moneyText(cost);
    _sell.text = _moneyText(sell);
    _qty.text = qty > 0 ? StockQtyFormat.format(qty) : '';
    _baseKind = baseKind;
    _bal = null;
    _units = const [];
    _unit = null;
    if (productId != null) unawaited(_loadUnits(productId, line));
    _mode = _Mode.product;
    _savedMarkup = null;
    _markup.text = '';
    if (productId != null) {
      ProductRepository().getMarkupPercent(productId).then((m) {
        if (!mounted || _productId != productId) return;
        _savedMarkup = m;
        if (m != null) {
          _setPriceText(_markup, MarkupPricing.format(m));
        } else {
          _onSellTyped('');
        }
        setState(() {});
      }).catchError((_) {});
      DatabaseHelper().database
          .then((db) => StockEngine.balances(db, productId))
          .then((b) {
            if (mounted) setState(() => _bal = b);
          })
          .catchError((_) {});
    }
    setState(() {});
  }

  /// و4: الوحدة الافتراضية = آخر وحدة اشترى بها الصنف، وأول مرة أكبر وحدة.
  Future<void> _loadUnits(int productId, PurchaseLine? line) async {
    try {
      final db = await DatabaseHelper().database;
      final units = await ProductUnits.bigUnits(db, productId);
      UnitDef? pick;
      if (line != null) {
        if (line.boughtByUnit) {
          pick = units.where((u) => u.id == line.unitVariantId).firstOrNull ??
              UnitDef(
                id: line.unitVariantId,
                name: line.unitName!,
                factor: line.unitFactor,
              );
          if (!units.any((u) => u.id == pick!.id)) units.add(pick);
        }
      } else {
        pick = await ProductUnits.defaultPurchaseUnit(db, productId);
      }
      if (!mounted || _productId != productId) return;
      setState(() => _units = units);
      _setUnit(pick);
    } catch (_) {}
  }

  /// يبدّل الوحدة ويحوّل الكمية والشراء المكتوبين إليها.
  void _setUnit(UnitDef? u) {
    final oldF = _factor;
    final newF = u?.factor ?? 1;
    final q = _num(_qty.text);
    final c = _money(_cost.text);
    _unit = u;
    if (q > 0) _qty.text = StockQtyFormat.format(q * oldF / newF);
    if (c > 0) _setPriceText(_cost, _moneyText(c / oldF * newF));
    setState(() {});
  }

  Future<void> _pick(PurchasePickHit h) async {
    if (h.isCatalog) {
      final parent = await _repo.findFamilyByName(h.title, h.familyKind);
      await _openFamily(
        parentId: parent,
        name: h.title,
        kind: h.familyKind,
        catalog: h,
      );
      return;
    }
    if (h.isFamily) {
      await _openFamily(
        parentId: h.familyParentId,
        name: h.title,
        kind: h.familyKind,
      );
      return;
    }
    final dup = widget.existing.where(
      (l) => l.productId != null && l.productId == h.productId,
    );
    if (dup.isNotEmpty && widget.editLine == null) {
      final merge = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('الصنف موجود في القائمة'),
          content: Text(
            '«${h.title}» في القائمة. تدمج الكمية أم سطراً ثانياً بسعر آخر؟',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('سطر ثانٍ'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('دمج الكمية'),
            ),
          ],
        ),
      );
      if (merge == null) return;
      if (merge) {
        final d = dup.first;
        _fillProduct(
          productId: d.productId,
          name: d.name,
          barcode: d.barcode,
          cost: d.unitCost,
          sell: d.sellPrice ?? h.sellPrice,
          qty: d.qty,
          baseKind: d.stockBaseKind,
          lineGid: d.globalId,
          line: d,
        );
        return;
      }
    }
    _fillProduct(
      productId: h.productId,
      name: h.title,
      barcode: h.barcode,
      cost: h.buyPrice,
      sell: h.sellPrice,
      baseKind: h.stockBaseKind,
    );
  }

  Future<void> _openFamily({
    int? parentId,
    required String name,
    required int kind,
    PurchasePickHit? catalog,
  }) async {
    for (final g in _grades) {
      g.dispose();
    }
    _grades.clear();
    _familyParentId = parentId;
    _familyKind = kind;
    _familyName.text = name;
    final inList = widget.existing.where(
      (x) =>
          x.isFluid &&
          (parentId != null
              ? x.familyParentId == parentId
              : (x.familyName ?? '').trim().toLowerCase() ==
                    name.trim().toLowerCase()),
    );
    if (parentId != null) {
      final snaps = await OilProductGradesRepository.instance
          .loadGradeSnapshotsForParent(parentId);
      final db = await DatabaseHelper().database;
      for (final s in snaps) {
        final b = await StockEngine.balances(db, s.linkedProductId);
        final l = inList.where((x) => x.productId == s.linkedProductId);
        _grades.add(
          _GradeRow(
            productId: s.linkedProductId,
            viscosity: s.input.viscosity,
            qty: l.isEmpty ? 0 : l.first.qty,
            cost: l.isEmpty ? 0 : l.first.unitCost,
            sell: l.isEmpty
                ? s.input.sellPrice
                : (l.first.sellPrice ?? s.input.sellPrice),
            balance: b.shop + b.store,
            avgCost: b.avgCost,
            lineGid: l.isEmpty ? null : l.first.globalId,
            savedMarkup: s.input.markupPercent,
          ),
        );
      }
    }
    // لزوجات جديدة سبق أن أُضيفت لهذه العائلة في القائمة.
    for (final l in inList.where((x) => x.productId == null)) {
      _grades.add(
        _GradeRow(
          viscosity: l.viscosity ?? '',
          qty: l.qty,
          cost: l.unitCost,
          sell: l.sellPrice ?? 0,
          lineGid: l.globalId,
          catalogId: l.catalogId,
        ),
      );
    }
    if (catalog != null) {
      final v = (catalog.catalogViscosity ?? '').trim().toLowerCase();
      final has = _grades.any(
        (g) => g.viscosity.text.trim().toLowerCase() == v,
      );
      if (!has) {
        _grades.add(
          _GradeRow(
            viscosity: catalog.catalogViscosity ?? '',
            sell: catalog.catalogSellPerLiter ?? 0,
            catalogId: catalog.catalogId,
          ),
        );
      }
    }
    if (_grades.isEmpty) _grades.add(_GradeRow());
    if (mounted) setState(() => _mode = _Mode.family);
  }

  // صنف جديد أو عائلة جديدة: شاشة «إضافة منتج» الكاملة (طلب صاحب المحل).
  Future<void> _newProduct() => _openFull(0);

  Future<void> _newFamily(int kind) =>
      _openFull(kind == ProductVariantKind.oilFamily ? 5 : 4);

  Future<void> _openFull(int stockType) async {
    final another = await openPurchaseProductScreen(
      context,
      list: widget.list,
      existing: widget.existing,
      stockType: stockType,
      name: _search.text.trim(),
    );
    if (another == null || !mounted) return;
    Navigator.of(context).pop(another);
  }

  Future<bool> _save() async {
    if (_saving) return false;
    final items = <PurchaseLine>[];
    final removed = <String>[];
    if (_mode == _Mode.product) {
      final name = _name.text.trim();
      final entered = _num(_qty.text);
      if (name.isEmpty) return _err('اكتب اسم الصنف');
      if (entered <= 0) return _err('اكتب الكمية المشتراة');
      final u = _unit;
      if (u != null) {
        final bad = ProductUnits.checkEntered(
          entered: entered,
          factor: u.factor,
          stockBaseKind: _baseKind,
          unitName: u.name,
        );
        if (bad != null) return _err(bad);
      }
      final qty = entered * _factor;
      if (_productId == null) {
        final same = widget.existing.where(
          (l) =>
              l.productId == null &&
              l.globalId != _lineGid &&
              l.name.trim().toLowerCase() == name.toLowerCase(),
        );
        if (same.isNotEmpty)
          return _err('صنف جديد بالاسم نفسه موجود في القائمة');
      }
      final pid = _productId;
      final mk = MarkupPricing.parsePercent(_markup.text);
      if (pid != null && mk != null && mk != _savedMarkup) {
        await ProductRepository().setMarkupPercent(pid, mk);
      }
      items.add(
        PurchaseLine(
          globalId: _lineGid,
          productId: _productId,
          name: name,
          qty: qty,
          unitCost: _baseCost,
          sellPrice: _money(_sell.text) > 0 ? _money(_sell.text) : null,
          barcode: _barcode.text.trim().isEmpty ? null : _barcode.text.trim(),
          isNew: _productId == null,
          stockBaseKind: _baseKind,
          unitVariantId: u?.id,
          unitName: u?.name,
          unitFactor: _factor,
        ),
      );
    } else if (_mode == _Mode.family) {
      final fam = _familyName.text.trim();
      if (fam.isEmpty)
        return _err('اكتب اسم ${_isOilMode ? 'الزيت' : 'الهيدروليك'}');
      final seen = <String>{};
      for (final g in _grades) {
        final vis = g.viscosity.text.trim();
        final qty = _num(g.qty.text);
        if (qty <= 0) {
          if (g.lineGid != null) removed.add(g.lineGid!);
          continue;
        }
        if (vis.isEmpty)
          return _err('اكتب ${_isOilMode ? 'اللزوجة' : 'الدرجة'}');
        if (!seen.add(vis.toLowerCase())) return _err('«$vis» مكررة');
        final gpid = g.productId;
        final gmk = MarkupPricing.parsePercent(g.markup.text);
        if (gpid != null && gmk != null && gmk != g.savedMarkup) {
          await ProductRepository().setMarkupPercent(gpid, gmk);
        }
        items.add(
          PurchaseLine(
            globalId: g.lineGid,
            productId: g.productId,
            name: '$fam — $vis',
            qty: qty,
            unitCost: _money(g.cost.text),
            sellPrice: _money(g.sell.text) > 0 ? _money(g.sell.text) : null,
            isNew: g.productId == null,
            familyParentId: _familyParentId,
            familyName: fam,
            viscosity: vis,
            familyKind: _familyKind,
            catalogId: g.catalogId,
            stockBaseKind: 3,
          ),
        );
      }
      if (items.isEmpty && removed.isEmpty) {
        return _err('اكتب كمية لزوجة واحدة على الأقل');
      }
    } else {
      return false;
    }
    setState(() => _saving = true);
    try {
      if (removed.isNotEmpty) {
        await _repo.deleteLines(widget.list.globalId, removed);
      }
      await _repo.saveLines(widget.list.globalId, items);
      return true;
    } catch (e) {
      return _err('تعذّر الحفظ: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _err(String m) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    return false;
  }

  Future<void> _saveAndBack() async {
    if (await _save() && mounted) Navigator.of(context).pop();
  }

  Future<void> _saveAndAnother() async {
    if (await _save() && mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return _Themed(
      child: Scaffold(
        appBar: OilChangeFormTheme.appBar(
          context: context,
          title: 'إضافة صنف',
          actions: const [],
        ),
        body: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            if (_mode == _Mode.search) ..._searchBody(),
            if (_mode == _Mode.product) ..._productBody(),
            if (_mode == _Mode.family) ..._familyBody(),
          ],
        ),
        bottomNavigationBar: _mode == _Mode.search
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 52,
                          child: OutlinedButton.icon(
                            onPressed: _saving ? null : _saveAndAnother,
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('حفظ وصنف آخر'),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: SizedBox(
                          height: 52,
                          child: FilledButton.icon(
                            onPressed: _saving ? null : _saveAndBack,
                            icon: const Icon(Icons.check_rounded),
                            label: const Text('حفظ ورجوع'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _searchTile({
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? trailing,
    bool accent = false,
    required VoidCallback onTap,
  }) {
    final gold = OilChangeFormTheme.goldOf(context);
    final radius = OilChangeFormTheme.radiusOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Ink(
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md, vertical: AppSpacing.sm + 2),
            decoration: OilChangeFormTheme.fieldContainerDecoration(context),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: gold.withValues(alpha: accent ? 0.18 : 0.12),
                    borderRadius: radius,
                  ),
                  child: Icon(icon, color: gold, size: 20),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: accent
                              ? gold
                              : OilChangeFormTheme.emphasisText(context),
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle,
                          style: TextStyle(
                            color: OilChangeFormTheme.secondaryText(context),
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
                ?trailing,
                Icon(Icons.chevron_right_rounded,
                    color: OilChangeFormTheme.secondaryText(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _searchBody() => [
    TextField(
      controller: _search,
      autofocus: true,
      onChanged: _onSearch,
      decoration: OilChangeFormTheme.field(
        context: context,
        labelText: 'ابحث بالاسم أو الباركود',
        prefixIcon: Icon(
          Icons.search_rounded,
          color: OilChangeFormTheme.goldOf(context),
        ),
      ),
    ),
    const SizedBox(height: AppSpacing.lg),
    if (_hits.isNotEmpty) ...[
      const FormSectionTitle('النتائج', icon: Icons.manage_search_rounded),
      for (final h in _hits)
        _searchTile(
          icon: h.isFamily || h.isCatalog
              ? Icons.oil_barrel_rounded
              : Icons.inventory_2_outlined,
          title: h.isCatalog ? '${h.title} · ${h.catalogViscosity}' : h.title,
          subtitle: h.isCatalog
              ? 'من الكتالوج: أول شراء يحوّله زيت مخزون'
              : h.isFamily
              ? (h.familyKind == ProductVariantKind.oilFamily
                    ? 'زيت — عائلة'
                    : 'هيدروليك — عائلة')
              : 'آخر سعر شراء ${IraqiCurrencyFormat.formatIqd(h.buyPrice)}',
          trailing: h.isCatalog ? const _NewBadge(catalog: true) : null,
          onTap: () => _pick(h),
        ),
      const SizedBox(height: AppSpacing.md),
    ],
    const FormSectionTitle('صنف غير موجود؟', icon: Icons.add_circle_outline),
    _searchTile(
      icon: Icons.add_box_outlined,
      title: 'صنف جديد',
      subtitle: 'قطعة أو كغم أو لتر، مع وحدة كبرى إن وُجدت',
      accent: true,
      onTap: _newProduct,
    ),
    _searchTile(
      icon: Icons.oil_barrel_outlined,
      title: 'زيت — عائلة جديدة',
      subtitle: 'ماركة زيت بلزوجاتها',
      accent: true,
      onTap: () => _newFamily(ProductVariantKind.oilFamily),
    ),
    _searchTile(
      icon: Icons.water_drop_outlined,
      title: 'هيدروليك — عائلة جديدة',
      subtitle: 'زيت هيدروليك بدرجاته',
      accent: true,
      onTap: () => _newFamily(ProductVariantKind.hydraulicFamily),
    ),
  ];

  Widget _balances(double? shop, double? store, double? avg, String unit) {
    Widget cell(String label, String v) => Expanded(
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.sm),
        decoration: OilChangeFormTheme.fieldContainerDecoration(context),
        child: Column(
          children: [
            Text(
              label,
              style: TextStyle(
                color: OilChangeFormTheme.goldOf(context),
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(v, style: const TextStyle(fontWeight: FontWeight.w800)),
          ],
        ),
      ),
    );
    return Row(
      children: [
        cell('المحل', '${StockQtyFormat.format(shop ?? 0)} $unit'),
        const SizedBox(width: AppSpacing.sm),
        cell('المخزن', '${StockQtyFormat.format(store ?? 0)} $unit'),
        const SizedBox(width: AppSpacing.sm),
        cell('متوسط الكلفة', IraqiCurrencyFormat.formatIqd(avg ?? 0)),
      ],
    );
  }

  List<Widget> _productBody() {
    final isNew = _productId == null;
    final unit = _baseKind == 3 ? 'لتر' : (_baseKind == 1 ? 'كغم' : 'قطعة');
    final gold = OilChangeFormTheme.goldOf(context);
    IconData kindIcon(int k) => switch (k) {
          1 => Icons.scale_outlined,
          3 => Icons.water_drop_outlined,
          _ => Icons.category_outlined,
        };
    return [
      const FormSectionTitle('الصنف', icon: Icons.inventory_2_outlined),
      if (isNew)
        const Padding(
          padding: EdgeInsets.only(bottom: AppSpacing.sm),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: _NewBadge(),
          ),
        ),
      TextField(
        controller: _name,
        enabled: isNew,
        decoration: OilChangeFormTheme.field(
          context: context,
          labelText: 'اسم الصنف',
          prefixIcon: Icon(Icons.label_outline_rounded, color: gold),
        ),
      ),
      if (!isNew && _bal != null) ...[
        const SizedBox(height: AppSpacing.md),
        _balances(_bal!.shop, _bal!.store, _bal!.avgCost, unit),
      ],
      if (isNew) ...[
        const SizedBox(height: AppSpacing.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 3,
              child: TextField(
                controller: _barcode,
                decoration: OilChangeFormTheme.field(
                  context: context,
                  labelText: 'الباركود (اختياري)',
                  prefixIcon: Icon(Icons.qr_code_2_rounded, color: gold),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              flex: 2,
              child: FormSelectBox(
                label: 'الوحدة',
                icon: kindIcon(_baseKind),
                value: unit,
                options: [
                  for (final k in const [0, 1, 3])
                    FormSelectOption(
                      label: k == 3 ? 'لتر' : (k == 1 ? 'كغم' : 'قطعة'),
                      icon: kindIcon(k),
                      selected: _baseKind == k,
                      onTap: () => setState(() => _baseKind = k),
                    ),
                ],
              ),
            ),
          ],
        ),
      ],
      const SizedBox(height: AppSpacing.lg),
      const FormSectionTitle('الشراء', icon: Icons.shopping_bag_outlined),
      if (_units.isNotEmpty) ...[
        _unitPicker(unit),
        const SizedBox(height: AppSpacing.md),
      ],
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              controller: _qty,
              autofocus: !isNew,
              onChanged: (_) => setState(() {}),
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              style: const TextStyle(fontWeight: FontWeight.w800),
              decoration: OilChangeFormTheme.field(
                context: context,
                labelText: 'الكمية (${_unit?.name ?? unit})',
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: TextField(
              controller: _cost,
              onChanged: _onCostTyped,
              keyboardType: TextInputType.number,
              inputFormatters: [IraqiCurrencyFormat.moneyInputFormatter()],
              style: const TextStyle(fontWeight: FontWeight.w800),
              decoration: OilChangeFormTheme.field(
                context: context,
                labelText: 'سعر ال${_unit?.name ?? unit}',
              ),
            ),
          ),
        ],
      ),
      if (_unit != null) ...[
        const SizedBox(height: AppSpacing.xs),
        _unitHint(unit),
      ],
      const SizedBox(height: AppSpacing.lg),
      const FormSectionTitle('البيع', icon: Icons.sell_outlined),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              controller: _sell,
              onChanged: _onSellTyped,
              keyboardType: TextInputType.number,
              inputFormatters: [IraqiCurrencyFormat.moneyInputFormatter()],
              decoration: OilChangeFormTheme.field(
                context: context,
                labelText: 'سعر بيع ال$unit',
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: TextField(
              controller: _markup,
              onChanged: _onMarkupTyped,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.end,
              decoration: OilChangeFormTheme.field(
                context: context,
                labelText: 'نسبة الربح',
                hintText: '20',
              ).copyWith(suffixText: '٪'),
            ),
          ),
        ],
      ),
    ];
  }

  Widget _unitPicker(String base) => FormSelectBox(
        label: 'أشتري بـ',
        icon: _unit == null
            ? Icons.category_outlined
            : Icons.inventory_2_outlined,
        value: _unit == null
            ? base
            : '${_unit!.name} (${StockQtyFormat.format(_unit!.factor)} $base)',
        options: [
          FormSelectOption(
            label: base,
            subtitle: 'السعر والكمية لل$base الواحدة',
            icon: Icons.category_outlined,
            selected: _unit == null,
            onTap: () => _setUnit(null),
          ),
          for (final u in _units)
            FormSelectOption(
              label: u.name,
              subtitle: 'فيه ${StockQtyFormat.format(u.factor)} $base',
              icon: Icons.inventory_2_outlined,
              selected: _unit?.id == u.id,
              onTap: () => _setUnit(u),
            ),
        ],
      );

  /// «= 960 قطعة، القطعة بـ 2,000».
  Widget _unitHint(String base) {
    final q = _num(_qty.text) * _factor;
    final c = _baseCost;
    final parts = [
      if (q > 0) '= ${StockQtyFormat.format(q)} $base',
      if (c > 0) 'ال$base بـ ${IraqiCurrencyFormat.formatInt(c)}',
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    return Text(
      parts.join('، '),
      style: TextStyle(
        color: OilChangeFormTheme.goldOf(context),
        fontWeight: FontWeight.w700,
        fontSize: 12.5,
      ),
    );
  }

  List<Widget> _familyBody() {
    final gold = OilChangeFormTheme.goldOf(context);
    final noun = _isOilMode ? 'لزوجة' : 'درجة';
    return [
      TextField(
        controller: _familyName,
        enabled: _familyParentId == null,
        decoration: OilChangeFormTheme.field(
          context: context,
          labelText: _isOilMode ? 'اسم الزيت (الماركة)' : 'اسم الهيدروليك',
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      Text(
        '$noun بلا كمية لا تدخل القائمة. الكمية باللتر وسعر الشراء للتر.',
        style: TextStyle(
          color: OilChangeFormTheme.secondaryText(context),
          fontSize: 12.5,
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      for (final g in _grades)
        Container(
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: OilChangeFormTheme.fieldContainerDecoration(context),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: g.productId != null
                        ? Text(
                            g.viscosity.text,
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              color: OilChangeFormTheme.emphasisText(context),
                            ),
                          )
                        : TextField(
                            controller: g.viscosity,
                            decoration: OilChangeFormTheme.field(
                              context: context,
                              labelText: _isOilMode ? 'اللزوجة' : 'الدرجة',
                              hintText: _isOilMode
                                  ? 'مثال: 5W30'
                                  : 'مثال: ISO VG 46',
                              isDense: true,
                            ),
                          ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  if (g.productId == null)
                    const _NewBadge()
                  else
                    Text(
                      'الرصيد ${StockQtyFormat.format(g.balance ?? 0)} لتر',
                      style: TextStyle(color: gold, fontSize: 12),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: g.qty,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: OilChangeFormTheme.field(
                        context: context,
                        labelText: 'لترات',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: TextField(
                      controller: g.cost,
                      onChanged: (_) => setState(g.onCost),
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        IraqiCurrencyFormat.moneyInputFormatter(),
                      ],
                      decoration: OilChangeFormTheme.field(
                        context: context,
                        labelText: 'شراء/لتر',
                        helperText: g.avgCost == null || g.avgCost! <= 0
                            ? null
                            : 'المتوسط ${IraqiCurrencyFormat.formatInt(g.avgCost!)}',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: TextField(
                      controller: g.sell,
                      onChanged: (_) => setState(g.onSell),
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        IraqiCurrencyFormat.moneyInputFormatter(),
                      ],
                      decoration: OilChangeFormTheme.field(
                        context: context,
                        labelText: 'بيع/لتر',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              FractionallySizedBox(
                alignment: AlignmentDirectional.centerEnd,
                widthFactor: 0.5,
                child: TextField(
                  controller: g.markup,
                  onChanged: (_) => setState(g.onMarkup),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.end,
                  decoration: OilChangeFormTheme.field(
                    context: context,
                    labelText: 'نسبة الربح ٪',
                    isDense: true,
                  ).copyWith(suffixText: '٪'),
                ),
              ),
            ],
          ),
        ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilledButton.tonalIcon(
          onPressed: () => setState(() => _grades.add(_GradeRow())),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(noun),
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      Text(
        'عبوات البيع (4 لترات…) للزوجة الجديدة تُضاف من شاشة الصنف بعد الاستلام.',
        style: TextStyle(
          color: OilChangeFormTheme.secondaryText(context),
          fontSize: 12,
        ),
      ),
    ];
  }
}
