import 'dart:async' show Timer, unawaited;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';

import '../../assistant/exec/assistant_prefill.dart';
import '../../guides/guide_anchor.dart';
import '../../models/expense.dart';
import '../../printing/receipt_builders.dart';
import '../../printing/receipt_printer.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permissions_provider.dart';
import '../../services/cloud_sync_service.dart';
import '../../services/database_helper.dart';
import '../../services/permission_service.dart';
import '../../utils/iraqi_currency_format.dart';
import '../../utils/screen_layout.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';
import 'expense_categories_screen.dart';
import 'expense_form.dart';
import 'expense_receipt_printer.dart';
import 'expense_report_printer.dart';
import 'expense_schedules_screen.dart';
import 'expenses_analytics_view.dart';
import 'expenses_export.dart';

final _dayFmt = DateFormat('dd/MM/yyyy', 'en');
const _arWeekdays = [
  'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد',
];

const _red = Color(0xFFE53935);
const _amber = Color(0xFFF59E0B);

enum _Preset { today, thisWeek, thisMonth, lastMonth, thisYear }

class _AddIntent extends Intent {
  const _AddIntent();
}

class _SearchIntent extends Intent {
  const _SearchIntent();
}

class _RefreshIntent extends Intent {
  const _RefreshIntent();
}

class _CloseIntent extends Intent {
  const _CloseIntent();
}

/// شاشة المصروفات: سجل مجمّع بالأيام مع شريط المستحقات (الهاتف)،
/// جدول مرتب مع لوحة تفاصيل (الحاسوب)، وتحليلات.
class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key, this.assistantPrefill});

  /// مصروف عبّأه المساعد: يُفتح النموذج معبّأً بعد التحميل.
  final AssistantPrefill? assistantPrefill;

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  late DateTime _from;
  late DateTime _to;

  List<ExpenseCategory> _categories = const [];
  List<ExpenseEntry> _items = const [];
  List<ExpenseEntry> _due = const [];
  bool _loading = true;

  int? _categoryId;
  String _status = 'all'; // all|paid|pending
  String? _paySource;
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _searchDebounce;
  bool _searchOpen = false;

  double _total = 0;
  int _count = 0;
  ({double todayPaid, double monthPaid, double pendingTotal, int pendingCount})
      _quick = (todayPaid: 0, monthPaid: 0, pendingTotal: 0, pendingCount: 0);

  int? _highlightId;
  int? _selectedId;
  bool _dueExpanded = true;
  int _reloadToken = 0;

  int _sortColumn = 0;
  bool _sortAsc = false;

  String get _aggStatus => _status == 'all' ? 'paid' : _status;

  bool get _hasFilters =>
      _categoryId != null || _status != 'all' || _paySource != null;

  String? _actorName() {
    try {
      final n = context.read<AuthProvider>().displayName.trim();
      return n.isEmpty ? null : n;
    } catch (_) {
      return null;
    }
  }

  bool _canManage(BuildContext context) {
    try {
      return context
          .watch<PermissionsProvider>()
          .can(PermissionKeys.expensesManage);
    } catch (_) {
      return true;
    }
  }

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _from = DateTime(now.year, now.month, 1);
    _to = DateTime(now.year, now.month, now.day);
    _searchCtrl.addListener(_onSearchChanged);
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.removeListener(_onSearchChanged);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) unawaited(_reload());
    });
  }

  Future<void> _bootstrap() async {
    try {
      await DatabaseHelper().generateDueRecurringExpenses();
    } catch (_) {}
    await _reload();
    final ap = widget.assistantPrefill;
    if (ap != null && mounted) await _openForm(assistant: ap);
  }

  Future<void> _reload() async {
    if (!mounted) return;
    setState(() => _loading = true);
    final db = DatabaseHelper();
    final q = _searchCtrl.text;
    final cats = (await db.getExpenseCategories())
        .map(ExpenseCategory.fromMap)
        .toList();
    final rows = await db.getExpenses(
      from: _from,
      to: _to,
      categoryId: _categoryId,
      status: _status,
      paySource: _paySource,
      query: q,
    );
    final total = await db.sumExpensesFiltered(
      from: _from,
      to: _to,
      categoryId: _categoryId,
      status: _aggStatus,
      paySource: _paySource,
      query: q,
    );
    final count = await db.countExpensesFiltered(
      from: _from,
      to: _to,
      categoryId: _categoryId,
      status: _aggStatus,
      paySource: _paySource,
      query: q,
    );
    final quick = await db.expenseQuickTotals();
    final due = (await db.getDueExpenses(
      upTo: DateTime.now().add(const Duration(days: 7)),
    ))
        .map(ExpenseEntry.fromJoinedRow)
        .toList();
    if (!mounted) return;
    setState(() {
      _categories = cats;
      _items = rows.map(ExpenseEntry.fromJoinedRow).toList();
      _total = total;
      _count = count;
      _quick = quick;
      _due = due;
      _loading = false;
      _reloadToken++;
      if (_selectedId != null && !_items.any((e) => e.id == _selectedId)) {
        _selectedId = null;
      }
    });
  }

  Future<void> _refresh() async {
    CloudSyncService.instance.scheduleSyncSoon();
    await _reload();
  }

  // ───────────────────────── الإجراءات ─────────────────────────

  Future<void> _openForm({ExpenseEntry? existing, AssistantPrefill? assistant}) async {
    final wide = !ScreenLayout.of(context).isPhoneVariant;
    final canDelete = existing != null && _canManage(context);
    final res = await showExpenseForm(
      context,
      categories: _categories,
      existing: existing,
      assistant: assistant,
      actorName: _actorName(),
      canDelete: canDelete,
      asDialog: wide,
    );
    if (!mounted || res == null) return;
    if (res.deleteRequested && existing != null) {
      await _delete(existing);
      return;
    }
    if (!res.ok) return;
    final id = res.id;
    setState(() {
      _highlightId = id;
      _selectedId = id;
    });
    if (existing == null && id != null && !res.printed) {
      unawaited(_autoPrintNew(id));
    }
    await _reload();
    await Future<void>.delayed(const Duration(seconds: 3));
    if (mounted) setState(() => _highlightId = null);
  }

  /// سند صرف تلقائي إن فعّله المالك في قالب «سند صرف» وكانت طابعة مربوطة.
  Future<void> _autoPrintNew(int id) async {
    try {
      final row = await DatabaseHelper().getExpenseJoinedById(id);
      if (row == null || !mounted) return;
      await ReceiptPrinter.autoPrintAfterSave(
        context,
        document: ReceiptBuilders.expense(ExpenseEntry.fromJoinedRow(row)),
      );
    } catch (_) {}
  }

  Future<void> _delete(ExpenseEntry e) async {
    final paidCash = !e.isPending && e.paymentSource == ExpensePaySource.cash;
    final supplier = e.paymentSource == ExpensePaySource.supplier;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('حذف المصروف؟'),
          content: Text(
            '${e.categoryName}: ${IraqiCurrencyFormat.formatIqd(e.amount)}\n'
            '${paidCash ? 'سيعود مبلغه إلى الصندوق.' : supplier ? 'سيُلغى من حساب المورد.' : 'سيُحذف من القائمة.'}',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await DatabaseHelper().deleteExpense(id: e.id, actorName: _actorName());
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('حُذف المصروف')));
    await _reload();
  }

  Future<void> _pay(ExpenseEntry e) async {
    final r = await showPayExpenseDialog(context, e);
    if (r == null) return;
    final ok = await DatabaseHelper().markExpensePaid(
      id: e.id,
      paidAt: r.paidAt,
      paySource: r.source,
      supplierId: r.supplierId,
      actorName: _actorName(),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(ok ? 'سُجّل الدفع' : 'تعذّر تسجيل الدفع'),
    ));
    setState(() => _highlightId = e.id);
    await _reload();
  }

  Future<void> _receipt(ExpenseEntry e) =>
      ExpenseReceiptPrinter.show(e, context: context);

  Future<void> _openCategories() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const ExpenseCategoriesScreen()),
    );
    if (changed == true) await _reload();
  }

  Future<void> _openSchedules() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const ExpenseSchedulesScreen()),
    );
    if (changed == true) await _reload();
  }

  Future<void> _exportXlsx() => ExpensesExport.shareXlsx(
        context,
        from: _from,
        to: _to,
        categoryId: _categoryId,
        status: _status,
        paySource: _paySource,
        query: _searchCtrl.text,
      );

  Future<void> _report({required bool share}) async {
    final range = await showExpenseReportRangePicker(
      context,
      DateTimeRange(start: _from, end: _to),
      share: share,
    );
    if (range == null || !mounted) return;
    if (share) {
      await ExpenseReportPrinter.share(from: range.start, to: range.end);
    } else {
      await ExpenseReportPrinter.show(
          context: context, from: range.start, to: range.end);
    }
  }

  void _onMenu(String v) {
    switch (v) {
      case 'categories':
        unawaited(_openCategories());
      case 'schedules':
        unawaited(_openSchedules());
      case 'xlsx':
        unawaited(_exportXlsx());
      case 'pdf':
        unawaited(_report(share: true));
      case 'print':
        unawaited(_report(share: false));
      case 'refresh':
        unawaited(_refresh());
    }
  }

  // ───────────────────────── الفترة والفلاتر ─────────────────────────

  _Preset? get _activePreset {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final f = DateTime(_from.year, _from.month, _from.day);
    final t = DateTime(_to.year, _to.month, _to.day);
    if (f == today && t == today) return _Preset.today;
    if (f == today.subtract(const Duration(days: 6)) && t == today) {
      return _Preset.thisWeek;
    }
    if (f == DateTime(now.year, now.month, 1) && t == today) {
      return _Preset.thisMonth;
    }
    if (f == DateTime(now.year, now.month - 1, 1) &&
        t == DateTime(now.year, now.month, 0)) {
      return _Preset.lastMonth;
    }
    if (f == DateTime(now.year, 1, 1) && t == today) return _Preset.thisYear;
    return null;
  }

  String _presetLabel(_Preset? p) => switch (p) {
        _Preset.today => 'اليوم',
        _Preset.thisWeek => 'آخر 7 أيام',
        _Preset.thisMonth => 'هذا الشهر',
        _Preset.lastMonth => 'الشهر الماضي',
        _Preset.thisYear => 'هذا العام',
        null => '${_dayFmt.format(_from)} – ${_dayFmt.format(_to)}',
      };

  Future<void> _applyPreset(_Preset p) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      switch (p) {
        case _Preset.today:
          _from = today;
          _to = today;
        case _Preset.thisWeek:
          _from = today.subtract(const Duration(days: 6));
          _to = today;
        case _Preset.thisMonth:
          _from = DateTime(now.year, now.month, 1);
          _to = today;
        case _Preset.lastMonth:
          _from = DateTime(now.year, now.month - 1, 1);
          _to = DateTime(now.year, now.month, 0);
        case _Preset.thisYear:
          _from = DateTime(now.year, 1, 1);
          _to = today;
      }
    });
    await _reload();
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2018),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: DateTimeRange(start: _from, end: _to),
      builder: (ctx, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
    );
    if (range == null) return;
    setState(() {
      _from = range.start;
      _to = range.end;
    });
    await _reload();
  }

  Future<void> _showPeriodSheet() async {
    final active = _activePreset;
    await showModalBottomSheet<void>(
      context: context,
      // فوق شريط التنقل السفلي للتطبيق لا تحته.
      useRootNavigator: true,
      showDragHandle: true,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final p in _Preset.values)
                ListTile(
                  leading: Icon(
                    active == p
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    color: OilChangeFormTheme.goldOf(ctx),
                  ),
                  title: Text(_presetLabel(p)),
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(_applyPreset(p));
                  },
                ),
              ListTile(
                leading: Icon(Icons.edit_calendar_rounded,
                    color: OilChangeFormTheme.goldOf(ctx)),
                title: const Text('فترة مخصصة…'),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_pickRange());
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showFilterSheet() async {
    var cat = _categoryId;
    var status = _status;
    var source = _paySource;
    final applied = await showModalBottomSheet<bool>(
      context: context,
      // فوق شريط التنقل السفلي للتطبيق لا تحته.
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: Theme(
          data: OilChangeFormTheme.wrap(ctx, Theme.of(ctx)),
          child: StatefulBuilder(
            builder: (ctx, setS) {
              Widget group(String title, List<Widget> chips) => Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            style:
                                const TextStyle(fontWeight: FontWeight.w800)),
                        const SizedBox(height: 8),
                        Wrap(spacing: 8, runSpacing: 8, children: chips),
                      ],
                    ),
                  );
              return SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      group('الحالة', [
                        for (final s in const [
                          ('all', 'الكل'),
                          ('paid', 'مدفوع'),
                          ('pending', 'مستحق'),
                        ])
                          ChoiceChip(
                            label: Text(s.$2),
                            selected: status == s.$1,
                            onSelected: (_) => setS(() => status = s.$1),
                          ),
                      ]),
                      group('من أين دُفع', [
                        ChoiceChip(
                          label: const Text('الكل'),
                          selected: source == null,
                          onSelected: (_) => setS(() => source = null),
                        ),
                        for (final s in const [
                          ExpensePaySource.cash,
                          ExpensePaySource.outside,
                          ExpensePaySource.supplier,
                        ])
                          ChoiceChip(
                            label: Text(ExpensePaySource.label(s)),
                            selected: source == s,
                            onSelected: (_) => setS(() => source = s),
                          ),
                      ]),
                      group('التصنيف', [
                        ChoiceChip(
                          label: const Text('الكل'),
                          selected: cat == null,
                          onSelected: (_) => setS(() => cat = null),
                        ),
                        for (final c in _categories)
                          ChoiceChip(
                            avatar: Icon(expenseCategoryIconFor(c.icon, c.name),
                                size: 16),
                            label: Text(c.name),
                            selected: cat == c.id,
                            onSelected: (_) => setS(() => cat = c.id),
                          ),
                      ]),
                      Row(
                        children: [
                          TextButton(
                            onPressed: () => setS(() {
                              cat = null;
                              status = 'all';
                              source = null;
                            }),
                            child: const Text('مسح الفلاتر'),
                          ),
                          const Spacer(),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('تطبيق'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    if (applied != true) return;
    setState(() {
      _categoryId = cat;
      _status = status;
      _paySource = source;
    });
    await _reload();
  }

  Future<void> _showItemActions(ExpenseEntry e, bool canManage) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      // فوق شريط التنقل السفلي للتطبيق لا تحته.
      useRootNavigator: true,
      showDragHandle: true,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  '${e.categoryName} • ${IraqiCurrencyFormat.formatIqd(e.amount)}',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                subtitle: e.description.isEmpty ? null : Text(e.description),
              ),
              const Divider(height: 1),
              if (canManage)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('تعديل'),
                  onTap: () => Navigator.pop(ctx, 'edit'),
                ),
              if (canManage && e.isPending)
                ListTile(
                  leading: const Icon(Icons.check_circle_outline_rounded),
                  title: const Text('تسجيل الدفع'),
                  onTap: () => Navigator.pop(ctx, 'pay'),
                ),
              ListTile(
                leading: const Icon(Icons.receipt_long_outlined),
                title: const Text('سند صرف'),
                onTap: () => Navigator.pop(ctx, 'receipt'),
              ),
              if (canManage)
                ListTile(
                  leading: const Icon(Icons.delete_outline_rounded, color: _red),
                  title: const Text('حذف', style: TextStyle(color: _red)),
                  onTap: () => Navigator.pop(ctx, 'delete'),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (!mounted || v == null) return;
    switch (v) {
      case 'edit':
        await _openForm(existing: e);
      case 'pay':
        await _pay(e);
      case 'receipt':
        await _receipt(e);
      case 'delete':
        await _delete(e);
    }
  }

  // ───────────────────────── البناء ─────────────────────────

  List<PopupMenuEntry<String>> _menuItems() {
    PopupMenuItem<String> item(String v, IconData i, String t) => PopupMenuItem(
          value: v,
          child: ListTile(
            leading: Icon(i),
            title: Text(t),
            contentPadding: EdgeInsets.zero,
            dense: true,
          ),
        );
    return [
      item('schedules', Icons.event_repeat_rounded, 'المصروفات المتكررة'),
      item('categories', Icons.category_outlined, 'التصنيفات'),
      const PopupMenuDivider(),
      item('xlsx', Icons.table_chart_outlined, 'تصدير Excel'),
      item('pdf', Icons.picture_as_pdf_outlined, 'مشاركة تقرير PDF'),
      item('print', Icons.print_outlined, 'طباعة تقرير فترة'),
      const PopupMenuDivider(),
      item('refresh', Icons.refresh_rounded, 'تحديث'),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final layout = ScreenLayout.of(context);
    final isPhone = layout.isPhoneVariant;
    final canManage = _canManage(context);
    final themed = OilChangeFormTheme.wrap(context, Theme.of(context));
    final gold = OilChangeFormTheme.goldOf(context);

    final addButton = GuideAnchor(
      id: OilGuideAnchors.expensesAdd,
      child: isPhone
          ? FloatingActionButton.extended(
              heroTag: 'expenses_add',
              onPressed: () => unawaited(_openForm()),
              backgroundColor: gold,
              foregroundColor: Colors.black,
              icon: const Icon(Icons.add_rounded),
              label: const Text('مصروف جديد',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            )
          : IconButton(
              tooltip: 'مصروف جديد (Ctrl+N)',
              onPressed: () => unawaited(_openForm()),
              icon: const Icon(Icons.add_circle_outline_rounded),
            ),
    );

    final scaffold = Builder(
      builder: (ctx) => Scaffold(
        backgroundColor: Theme.of(ctx).scaffoldBackgroundColor,
        floatingActionButton: isPhone ? addButton : null,
        appBar: OilChangeFormTheme.appBar(
          context: ctx,
          title: 'المصروفات',
          bottom: TabBar(
            labelColor: gold,
            indicatorColor: gold,
            unselectedLabelColor: OilChangeFormTheme.secondaryText(ctx),
            tabs: const [Tab(text: 'السجل'), Tab(text: 'تحليلات')],
          ),
          actions: [
            IconButton(
              tooltip: 'بحث (Ctrl+F)',
              onPressed: () {
                setState(() => _searchOpen = !_searchOpen);
                if (_searchOpen) _searchFocus.requestFocus();
              },
              icon: const Icon(Icons.search_rounded),
            ),
            if (!isPhone) addButton,
            PopupMenuButton<String>(
              tooltip: 'المزيد',
              icon: const Icon(Icons.more_vert_rounded),
              onSelected: _onMenu,
              itemBuilder: (_) => _menuItems(),
            ),
          ],
        ),
        body: TabBarView(
          children: [
            _ledger(ctx, isPhone: isPhone, canManage: canManage),
            ExpensesAnalyticsView(
              from: _from,
              to: _to,
              reloadToken: _reloadToken,
              onCategoryTap: (id) {
                setState(() => _categoryId = id);
                DefaultTabController.of(ctx).animateTo(0);
                unawaited(_reload());
              },
            ),
          ],
        ),
      ),
    );

    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.keyN, control: true): _AddIntent(),
        SingleActivator(LogicalKeyboardKey.keyN, meta: true): _AddIntent(),
        SingleActivator(LogicalKeyboardKey.keyF, control: true): _SearchIntent(),
        SingleActivator(LogicalKeyboardKey.keyF, meta: true): _SearchIntent(),
        SingleActivator(LogicalKeyboardKey.f5): _RefreshIntent(),
        SingleActivator(LogicalKeyboardKey.escape): _CloseIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _AddIntent: CallbackAction<_AddIntent>(onInvoke: (_) {
            unawaited(_openForm());
            return null;
          }),
          _SearchIntent: CallbackAction<_SearchIntent>(onInvoke: (_) {
            setState(() => _searchOpen = true);
            _searchFocus.requestFocus();
            return null;
          }),
          _RefreshIntent: CallbackAction<_RefreshIntent>(onInvoke: (_) {
            if (!_loading) unawaited(_refresh());
            return null;
          }),
          _CloseIntent: CallbackAction<_CloseIntent>(onInvoke: (_) {
            if (_searchCtrl.text.isNotEmpty) {
              _searchCtrl.clear();
            } else if (_searchOpen) {
              setState(() => _searchOpen = false);
            } else if (_selectedId != null) {
              setState(() => _selectedId = null);
            }
            return null;
          }),
        },
        child: Focus(
          autofocus: true,
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: DefaultTabController(
              length: 2,
              child: Theme(data: themed, child: scaffold),
            ),
          ),
        ),
      ),
    );
  }

  Widget _ledger(BuildContext ctx,
      {required bool isPhone, required bool canManage}) {
    final header = <Widget>[
      _SummaryCard(
        periodLabel: _presetLabel(_activePreset),
        total: _total,
        count: _count,
        todayPaid: _quick.todayPaid,
        pendingTotal: _quick.pendingTotal,
        pendingCount: _quick.pendingCount,
        statusLabel: _status == 'pending' ? 'المستحق' : 'المدفوع',
      ),
      const SizedBox(height: 10),
      _FilterBar(
        periodLabel: _presetLabel(_activePreset),
        onPeriod: _showPeriodSheet,
        onFilters: _showFilterSheet,
        filterCount: (_categoryId != null ? 1 : 0) +
            (_status != 'all' ? 1 : 0) +
            (_paySource != null ? 1 : 0),
        searchOpen: _searchOpen,
        searchCtrl: _searchCtrl,
        searchFocus: _searchFocus,
        onCloseSearch: () {
          _searchCtrl.clear();
          setState(() => _searchOpen = false);
        },
        chips: [
          if (_categoryId != null)
            _activeChip(
              _categories
                      .where((c) => c.id == _categoryId)
                      .map((c) => c.name)
                      .firstOrNull ??
                  'تصنيف',
              () => _categoryId = null,
            ),
          if (_status != 'all')
            _activeChip(_status == 'paid' ? 'مدفوع' : 'مستحق',
                () => _status = 'all'),
          if (_paySource != null)
            _activeChip(ExpensePaySource.label(_paySource),
                () => _paySource = null),
        ],
      ),
      if (_due.isNotEmpty) ...[
        const SizedBox(height: 10),
        _DueStrip(
          items: _due,
          expanded: _dueExpanded,
          onToggle: () => setState(() => _dueExpanded = !_dueExpanded),
          onPay: canManage ? _pay : null,
          onOpen: (e) => canManage
              ? unawaited(_openForm(existing: e))
              : unawaited(_showItemActions(e, false)),
          highlightId: _highlightId,
        ),
      ],
      const SizedBox(height: 10),
    ];

    if (_loading && _items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [...header, const _LoadingBox()],
      );
    }

    if (isPhone) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: _PhoneList(
          header: header,
          items: _items,
          highlightId: _highlightId,
          emptyText: _hasFilters || _searchCtrl.text.isNotEmpty
              ? 'لا نتائج بهذه الفلاتر.'
              : 'لا مصروفات في هذه الفترة.\nاضغط «مصروف جديد» لتسجيل أول مصروف.',
          onTap: (e) => canManage
              ? unawaited(_openForm(existing: e))
              : unawaited(_showItemActions(e, false)),
          onLongPress: (e) => unawaited(_showItemActions(e, canManage)),
        ),
      );
    }

    final selected = _items.where((e) => e.id == _selectedId).firstOrNull;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
            children: [
              ...header,
              _DesktopTable(
                items: _sorted(_items),
                sortColumn: _sortColumn,
                sortAsc: _sortAsc,
                onSort: (i, asc) => setState(() {
                  _sortColumn = i;
                  _sortAsc = asc;
                }),
                selectedId: _selectedId,
                highlightId: _highlightId,
                onSelect: (e) => setState(() => _selectedId = e.id),
                onOpen: (e) => canManage
                    ? unawaited(_openForm(existing: e))
                    : setState(() => _selectedId = e.id),
                emptyText: _hasFilters || _searchCtrl.text.isNotEmpty
                    ? 'لا نتائج بهذه الفلاتر.'
                    : 'لا مصروفات في هذه الفترة. اضغط Ctrl+N لتسجيل مصروف.',
              ),
            ],
          ),
        ),
        if (selected != null)
          _DetailPanel(
            e: selected,
            canManage: canManage,
            onClose: () => setState(() => _selectedId = null),
            onEdit: () => unawaited(_openForm(existing: selected)),
            onPay: () => unawaited(_pay(selected)),
            onReceipt: () => unawaited(_receipt(selected)),
            onDelete: () => unawaited(_delete(selected)),
          ),
      ],
    );
  }

  Widget _activeChip(String label, VoidCallback clear) => InputChip(
        label: Text(label),
        onDeleted: () {
          setState(clear);
          unawaited(_reload());
        },
      );

  List<ExpenseEntry> _sorted(List<ExpenseEntry> list) {
    final l = [...list];
    int cmp(ExpenseEntry a, ExpenseEntry b) => switch (_sortColumn) {
          1 => a.categoryName.compareTo(b.categoryName),
          2 => a.description.compareTo(b.description),
          3 => _beneficiary(a).compareTo(_beneficiary(b)),
          4 => a.paymentSource.compareTo(b.paymentSource),
          5 => a.status.index.compareTo(b.status.index),
          6 => a.amount.compareTo(b.amount),
          _ => a.occurredAt.compareTo(b.occurredAt),
        };
    l.sort((a, b) => _sortAsc ? cmp(a, b) : cmp(b, a));
    return l;
  }
}

String _beneficiary(ExpenseEntry e) {
  if (e.supplierName.isNotEmpty) return e.supplierName;
  if (e.employeeName.isNotEmpty) {
    return e.categoryKind == ExpenseKind.salary
        ? '${e.employeeName} (${salaryKindLabel(e.salaryKind)})'
        : e.employeeName;
  }
  return e.landlordOrProperty ?? '';
}

String _dayLabel(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'اليوم';
  if (diff == 1) return 'أمس';
  return '${_arWeekdays[day.weekday - 1]} ${_dayFmt.format(day)}';
}

// ───────────────────────── الأجزاء ─────────────────────────

class _LoadingBox extends StatelessWidget {
  const _LoadingBox();

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.all(40),
        child: Center(child: CircularProgressIndicator()),
      );
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.periodLabel,
    required this.total,
    required this.count,
    required this.todayPaid,
    required this.pendingTotal,
    required this.pendingCount,
    required this.statusLabel,
  });

  final String periodLabel;
  final double total;
  final int count;
  final double todayPaid;
  final double pendingTotal;
  final int pendingCount;
  final String statusLabel;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    final emph = OilChangeFormTheme.emphasisText(context);
    Widget mini(String label, String value, {Color? color}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TextStyle(fontSize: 11.5, color: sec)),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(value,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        color: color ?? emph)),
              ),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: OilChangeRoyalCard.decoration(cs,
          context: context, borderWidth: 1.4, radius: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('$statusLabel • $periodLabel',
                    style: TextStyle(fontSize: 12.5, color: sec)),
              ),
              Text('$count مصروف', style: TextStyle(fontSize: 12.5, color: sec)),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              IraqiCurrencyFormat.formatIqd(total),
              style: TextStyle(
                  fontSize: 26, fontWeight: FontWeight.w900, color: gold),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              mini('مدفوع اليوم', IraqiCurrencyFormat.formatIqd(todayPaid)),
              const SizedBox(width: 10),
              mini(
                'مستحق غير مدفوع${pendingCount > 0 ? ' ($pendingCount)' : ''}',
                IraqiCurrencyFormat.formatIqd(pendingTotal),
                color: pendingCount > 0 ? _amber : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.periodLabel,
    required this.onPeriod,
    required this.onFilters,
    required this.filterCount,
    required this.searchOpen,
    required this.searchCtrl,
    required this.searchFocus,
    required this.onCloseSearch,
    required this.chips,
  });

  final String periodLabel;
  final VoidCallback onPeriod;
  final VoidCallback onFilters;
  final int filterCount;
  final bool searchOpen;
  final TextEditingController searchCtrl;
  final FocusNode searchFocus;
  final VoidCallback onCloseSearch;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (searchOpen)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextField(
              controller: searchCtrl,
              focusNode: searchFocus,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'بحث في الوصف، التصنيف، رقم الفاتورة…',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: IconButton(
                  tooltip: 'إغلاق البحث',
                  onPressed: onCloseSearch,
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActionChip(
              avatar: Icon(Icons.calendar_month_rounded, size: 18, color: gold),
              label: Text(periodLabel),
              onPressed: onPeriod,
            ),
            ActionChip(
              avatar: Icon(Icons.tune_rounded, size: 18, color: gold),
              label: Text(filterCount == 0 ? 'فلترة' : 'فلترة ($filterCount)'),
              onPressed: onFilters,
            ),
            ...chips,
          ],
        ),
      ],
    );
  }
}

class _DueStrip extends StatelessWidget {
  const _DueStrip({
    required this.items,
    required this.expanded,
    required this.onToggle,
    required this.onPay,
    required this.onOpen,
    required this.highlightId,
  });

  final List<ExpenseEntry> items;
  final bool expanded;
  final VoidCallback onToggle;
  final Future<void> Function(ExpenseEntry)? onPay;
  final void Function(ExpenseEntry) onOpen;
  final int? highlightId;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sec = OilChangeFormTheme.secondaryText(context);
    final overdue = items.where((e) => e.isOverdue).length;
    final total = items.fold<double>(0, (s, e) => s + e.amount);
    final accent = overdue > 0 ? _red : _amber;
    return Container(
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.55), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              child: Row(
                children: [
                  Icon(Icons.notifications_active_outlined, color: accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'مستحقات ${items.length}'
                      '${overdue > 0 ? ' • $overdue متأخر' : ''}'
                      ' • ${IraqiCurrencyFormat.formatIqd(total)}',
                      style: TextStyle(
                          fontWeight: FontWeight.w800, color: cs.onSurface),
                    ),
                  ),
                  Icon(expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded),
                ],
              ),
            ),
          ),
          if (expanded)
            for (final e in items.take(8))
              InkWell(
                onTap: () => onOpen(e),
                child: Container(
                  color: e.id == highlightId
                      ? accent.withValues(alpha: 0.15)
                      : null,
                  padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
                  child: Row(
                    children: [
                      Icon(expenseCategoryIconFor(null, e.categoryName),
                          size: 18, color: sec),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              [
                                e.categoryName,
                                if (_beneficiary(e).isNotEmpty) _beneficiary(e),
                                if (e.description.isNotEmpty) e.description,
                              ].join(' • '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                            Text(
                              '${e.isOverdue ? 'متأخر منذ' : 'يستحق'} '
                              '${_dayFmt.format(e.dueDate ?? e.occurredAt)}',
                              style: TextStyle(
                                fontSize: 12,
                                color: e.isOverdue ? _red : sec,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(IraqiCurrencyFormat.formatIqd(e.amount),
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      const SizedBox(width: 6),
                      if (onPay != null)
                        FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          onPressed: () => onPay!(e),
                          child: const Text('دُفع'),
                        ),
                    ],
                  ),
                ),
              ),
          if (expanded && items.length > 8)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
              child: Text('و${items.length - 8} غيرها — اختر «مستحق» من الفلترة.',
                  style: TextStyle(fontSize: 12, color: sec)),
            ),
          if (expanded) const SizedBox(height: 4),
        ],
      ),
    );
  }
}

class _PhoneList extends StatelessWidget {
  const _PhoneList({
    required this.header,
    required this.items,
    required this.highlightId,
    required this.emptyText,
    required this.onTap,
    required this.onLongPress,
  });

  final List<Widget> header;
  final List<ExpenseEntry> items;
  final int? highlightId;
  final String emptyText;
  final void Function(ExpenseEntry) onTap;
  final void Function(ExpenseEntry) onLongPress;

  @override
  Widget build(BuildContext context) {
    final sec = OilChangeFormTheme.secondaryText(context);
    // تجميع بالأيام مع مجموع المدفوع لكل يوم.
    final groups = <DateTime, List<ExpenseEntry>>{};
    for (final e in items) {
      final d = DateTime(e.occurredAt.year, e.occurredAt.month, e.occurredAt.day);
      (groups[d] ??= []).add(e);
    }
    final rows = <Widget>[...header];
    if (items.isEmpty) {
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 16),
        child: Text(emptyText,
            textAlign: TextAlign.center, style: TextStyle(color: sec)),
      ));
    }
    for (final g in groups.entries) {
      final paid = g.value
          .where((e) => !e.isPending)
          .fold<double>(0, (s, e) => s + e.amount);
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 10, 4, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(_dayLabel(g.key),
                  style: TextStyle(fontWeight: FontWeight.w800, color: sec)),
            ),
            Text(IraqiCurrencyFormat.formatIqd(paid),
                style: TextStyle(fontWeight: FontWeight.w800, color: sec)),
          ],
        ),
      ));
      for (final e in g.value) {
        rows.add(_ExpenseTile(
          e: e,
          highlighted: e.id == highlightId,
          onTap: () => onTap(e),
          onLongPress: () => onLongPress(e),
        ));
      }
    }
    rows.add(const SizedBox(height: 90));
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      children: rows,
    );
  }
}

class _ExpenseTile extends StatelessWidget {
  const _ExpenseTile({
    required this.e,
    required this.highlighted,
    required this.onTap,
    required this.onLongPress,
  });

  final ExpenseEntry e;
  final bool highlighted;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    final who = _beneficiary(e);
    // المستحق لم يُدفع بعد: يُعرض موعده لا «من الصندوق».
    final sub = [
      if (e.isPending)
        'يستحق ${_dayFmt.format(e.dueDate ?? e.occurredAt)}'
      else
        ExpensePaySource.label(e.paymentSource),
      if (who.isNotEmpty) who,
      if (e.fromSchedule) 'متكرر',
    ].join(' • ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: highlighted ? gold.withValues(alpha: 0.14) : cs.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: e.isPending
                    ? (e.isOverdue ? _red : _amber).withValues(alpha: 0.6)
                    : gold.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: gold.withValues(alpha: 0.14),
                  child: Icon(expenseCategoryIconFor(null, e.categoryName),
                      size: 19, color: gold),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        e.description.isNotEmpty
                            ? '${e.categoryName} • ${e.description}'
                            : e.categoryName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: sec)),
                      // سطر خاص تحت الاسم حتى لا يضيّق عمود المبلغ على اسم التصنيف.
                      if (e.capitalizedAmount > 0.5)
                        Text(
                          'منه ${IraqiCurrencyFormat.formatIqd(e.capitalizedAmount)} في كلفة البضاعة',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: gold),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(IraqiCurrencyFormat.formatIqd(e.amount),
                        style: const TextStyle(
                            fontWeight: FontWeight.w900, fontSize: 14.5)),
                    if (e.isPending)
                      Text(e.isOverdue ? 'متأخر' : 'مستحق',
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: e.isOverdue ? _red : _amber)),
                    if (e.attachmentPath != null || e.attachmentUrl != null)
                      Icon(Icons.attach_file_rounded, size: 14, color: sec),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopTable extends StatelessWidget {
  const _DesktopTable({
    required this.items,
    required this.sortColumn,
    required this.sortAsc,
    required this.onSort,
    required this.selectedId,
    required this.highlightId,
    required this.onSelect,
    required this.onOpen,
    required this.emptyText,
  });

  final List<ExpenseEntry> items;
  final int sortColumn;
  final bool sortAsc;
  final void Function(int, bool) onSort;
  final int? selectedId;
  final int? highlightId;
  final void Function(ExpenseEntry) onSelect;
  final void Function(ExpenseEntry) onOpen;
  final String emptyText;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Text(emptyText,
            textAlign: TextAlign.center, style: TextStyle(color: sec)),
      );
    }
    DataColumn col(String t, {bool numeric = false}) => DataColumn(
          label: Text(t, style: const TextStyle(fontWeight: FontWeight.w800)),
          numeric: numeric,
          onSort: onSort,
        );
    return Container(
      decoration: OilChangeRoyalCard.decoration(cs,
          context: context, borderWidth: 1, radius: 14),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (ctx, c) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: c.maxWidth),
            child: DataTable(
              showCheckboxColumn: false,
              sortColumnIndex: sortColumn,
              sortAscending: sortAsc,
              headingRowColor:
                  WidgetStatePropertyAll(gold.withValues(alpha: 0.10)),
              columnSpacing: 22,
              dataRowMinHeight: 44,
              dataRowMaxHeight: 52,
              columns: [
                col('التاريخ'),
                col('التصنيف'),
                col('الوصف'),
                col('المستفيد'),
                col('من أين'),
                col('الحالة'),
                col('المبلغ', numeric: true),
              ],
              rows: [
                for (final e in items)
                  DataRow(
                    selected: e.id == selectedId,
                    color: WidgetStatePropertyAll(
                      e.id == highlightId
                          ? gold.withValues(alpha: 0.18)
                          : e.id == selectedId
                              ? gold.withValues(alpha: 0.10)
                              : null,
                    ),
                    onSelectChanged: (_) => onSelect(e),
                    onLongPress: () => onOpen(e),
                    cells: [
                      DataCell(Text(_dayFmt.format(e.occurredAt))),
                      DataCell(Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(expenseCategoryIconFor(null, e.categoryName),
                              size: 16, color: gold),
                          const SizedBox(width: 6),
                          Text(e.categoryName),
                        ],
                      )),
                      DataCell(ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 260),
                        child: Text(e.description,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                      ), onDoubleTap: () => onOpen(e)),
                      DataCell(Text(_beneficiary(e))),
                      DataCell(Text(e.isPending ? '—' : ExpensePaySource.label(e.paymentSource))),
                      DataCell(Text(
                        e.isPending ? (e.isOverdue ? 'متأخر' : 'مستحق') : 'مدفوع',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: e.isPending
                              ? (e.isOverdue ? _red : _amber)
                              : const Color(0xFF2E7D32),
                        ),
                      )),
                      DataCell(Tooltip(
                        message: e.capitalizedAmount > 0.5
                            ? 'منه ${IraqiCurrencyFormat.formatIqd(e.capitalizedAmount)} في كلفة البضاعة'
                            : '',
                        child: Text(
                            IraqiCurrencyFormat.formatIqd(e.amount) +
                                (e.capitalizedAmount > 0.5 ? ' *' : ''),
                            style: const TextStyle(fontWeight: FontWeight.w800)),
                      )),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailPanel extends StatelessWidget {
  const _DetailPanel({
    required this.e,
    required this.canManage,
    required this.onClose,
    required this.onEdit,
    required this.onPay,
    required this.onReceipt,
    required this.onDelete,
  });

  final ExpenseEntry e;
  final bool canManage;
  final VoidCallback onClose;
  final VoidCallback onEdit;
  final VoidCallback onPay;
  final VoidCallback onReceipt;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    Widget line(String k, String? v) => (v == null || v.trim().isEmpty)
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                    width: 110,
                    child: Text(k, style: TextStyle(color: sec, fontSize: 13))),
                Expanded(
                  child: Text(v,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          );
    return Container(
      width: 340,
      margin: const EdgeInsetsDirectional.fromSTEB(0, 14, 16, 16),
      padding: const EdgeInsets.all(16),
      decoration: OilChangeRoyalCard.decoration(cs,
          context: context, borderWidth: 1.4, radius: 16),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(expenseCategoryIconFor(null, e.categoryName), color: gold),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(e.categoryName,
                      style: const TextStyle(
                          fontWeight: FontWeight.w900, fontSize: 16)),
                ),
                IconButton(
                  tooltip: 'إغلاق',
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            Text(IraqiCurrencyFormat.formatIqd(e.amount),
                style: TextStyle(
                    fontSize: 24, fontWeight: FontWeight.w900, color: gold)),
            const SizedBox(height: 12),
            line('الوصف', e.description),
            if (e.capitalizedAmount > 0.5)
              line('في كلفة البضاعة',
                  '${IraqiCurrencyFormat.formatIqd(e.capitalizedAmount)} — لا يُطرح من الربح مرة ثانية'),
            line('الحالة',
                e.isPending ? (e.isOverdue ? 'متأخر' : 'مستحق') : 'مدفوع'),
            line('التاريخ', _dayFmt.format(e.occurredAt)),
            if (e.isPending && e.dueDate != null)
              line('يستحق', _dayFmt.format(e.dueDate!)),
            if (!e.isPending && e.paidAt != null)
              line('دُفع في', _dayFmt.format(e.paidAt!)),
            if (!e.isPending)
              line('من أين دُفع', ExpensePaySource.label(e.paymentSource)),
            line('المستفيد', _beneficiary(e)),
            line('رقم الفاتورة', e.invoiceRef),
            line('نوع الضريبة', e.taxKind),
            line('متكرر', e.fromSchedule ? 'نعم' : null),
            line('سجّله', e.createdByName),
            const SizedBox(height: 8),
            if (canManage && e.isPending)
              FilledButton.icon(
                onPressed: onPay,
                icon: const Icon(Icons.check_circle_outline_rounded),
                label: const Text('تسجيل الدفع'),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                if (canManage)
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: onEdit,
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('تعديل'),
                    ),
                  ),
                if (canManage) const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onReceipt,
                    icon: const Icon(Icons.receipt_long_outlined),
                    label: const Text('سند'),
                  ),
                ),
              ],
            ),
            if (canManage) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: _red),
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline_rounded),
                label: const Text('حذف المصروف'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
