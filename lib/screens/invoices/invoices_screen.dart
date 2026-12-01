import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart' hide TextDirection;
import '../../core/widgets/invoices/invoice_list_mode.dart';
import '../../providers/invoice_list_controller.dart';
import '../../providers/invoice_provider.dart';
import '../../providers/product_provider.dart';
import '../../models/invoice.dart';
import '../../printing/invoice_receipt_screen.dart';
import '../../printing/receipt_builders.dart';
import '../../printing/receipt_model.dart';
import '../../services/database_helper.dart';
import '../../utils/app_logger.dart';
import '../../utils/sale_receipt_pdf.dart';
import '../../utils/screen_layout.dart';
import '../../widgets/adaptive/master_detail_layout.dart';
import '../../widgets/invoice_detail_sheet.dart';
import '../../theme/design_tokens.dart';
import '../shift/work_shifts_calendar_screen.dart';
import 'add_invoice_screen.dart';
import 'parked_sales_screen.dart';
import 'process_return_screen.dart';

// ── Keyboard Shortcut Intents ─────────────────────────────────────────────────
/// اختصارات لوحة المفاتيح لشاشة الفواتير (الديسكتوب أولاً، تعمل على أي منصة).
class _NewInvoiceIntent extends Intent {
  const _NewInvoiceIntent();
}

class _FocusSearchIntent extends Intent {
  const _FocusSearchIntent();
}

class _CloseDetailIntent extends Intent {
  const _CloseDetailIntent();
}

/// تحدّد إن كانت الفاتورة قابلة لإنشاء مرتجع.
///
/// **لا تُسمح بالإرجاع** في الحالات:
/// - الفاتورة سبق وأن أُرتجعت ([Invoice.isReturned]).
/// - الفاتورة أصلاً فاتورة مرتجع لفاتورة أخرى ([Invoice.originalInvoiceId] != null).
/// - الفاتورة من نوع سند (تحصيل دين، تسديد قسط، دفع مورد).
/// - الفاتورة **بحتة الخدمات** — كل بنودها منتجات `isService=1`؛ فالخدمة قُدِّمت
///   بالفعل ولا يمكن إرجاعها مادياً. أمّا الفواتير المختلطة (سلع + خدمات)
///   فتسمح بالإرجاع لاختيار السلع فقط داخل شاشة الترجيع.
bool _canReturnInvoice(Invoice inv, Set<int> serviceProductIds) {
  if (inv.isReturned) return false;
  if (inv.originalInvoiceId != null) return false;
  switch (inv.type) {
    case InvoiceType.cash:
    case InvoiceType.credit:
    case InvoiceType.installment:
    case InvoiceType.delivery:
      break;
    case InvoiceType.debtCollection:
    case InvoiceType.installmentCollection:
    case InvoiceType.supplierPayment:
    case InvoiceType.openingDebt:
      return false;
  }
  if (inv.items.isNotEmpty &&
      inv.items.every((it) =>
          it.productId != null &&
          serviceProductIds.contains(it.productId))) {
    return false;
  }
  return true;
}

Color _invoiceStatusColor(Invoice invoice, ColorScheme cs) {
  if (invoice.isReturned) return cs.error;
  switch (invoice.type) {
    case InvoiceType.cash:
      return AppSemanticColors.success;
    case InvoiceType.credit:
    case InvoiceType.openingDebt:
      return AppSemanticColors.warning;
    case InvoiceType.installment:
      return cs.primary;
    case InvoiceType.delivery:
      return cs.secondary;
    case InvoiceType.debtCollection:
    case InvoiceType.installmentCollection:
      return cs.secondary;
    case InvoiceType.supplierPayment:
      return AppSemanticColors.supplier;
  }
}

final _numFmt  = NumberFormat('#,##0', 'ar');
final _dateFmt = DateFormat('dd/MM/yyyy', 'en');
final _dateTimeFmt = DateFormat('dd/MM/yyyy HH:mm', 'ar');

// ═════════════════════════════════════════════════════════════════════════════
class InvoicesScreen extends StatefulWidget {
  const InvoicesScreen({
    super.key,
    this.openInvoiceIdAfterLoad,
    this.mode = InvoiceListMode.full,
    this.listController,
    this.appBarTitle,
  });

  /// بعد التحميل (مثلاً من تنبيه «بيع سالب») — فتح تفاصيل الفاتورة تلقائياً.
  final int? openInvoiceIdAfterLoad;

  /// `viewOnly` — عارض بدون CTA بيع (فواتير غيار الزيت).
  final InvoiceListMode mode;

  /// مصدر بيانات بديل (مثلاً [OilChangeInvoiceProvider]).
  final InvoiceListController? listController;

  /// عنوان مخصّص لشريط التطبيق؛ الافتراضي «الفواتير».
  final String? appBarTitle;

  @override
  State<InvoicesScreen> createState() => _InvoicesScreenState();
}

class _InvoicesScreenState extends State<InvoicesScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final DatabaseHelper _db = DatabaseHelper();
  String _query = '';
  String _sort  = 'date_desc'; // date_desc | date_asc | amount_desc | amount_asc
  /// تجميع الفواتير تحت عناوين الورديات (فتح → إغلاق + اسم موظف الوردية).
  bool _groupByShift = true;
  Map<int, Map<String, dynamic>> _shiftById = {};
  String _shiftIdsSig = '';

  /// نوع العمل لكل فاتورة (غيار زيت، غسيل، بيع مباشر، استرجاع، بيع).
  Map<int, ReceiptKind> _kindById = {};

  /// اسم العمل المكتوب على البطاقة («غيار زيت»، «تبديل فلتر»…).
  Map<int, String> _labelById = {};
  String _kindIdsSig = '';

  /// الفاتورة المحدّدة لعرض تفاصيلها في الـ Detail Panel
  /// (وضع `MasterDetailLayout` على `tabletLG+` فقط).
  int? _selectedInvoiceId;

  static const _tabLabelsFull =
      ['الكل', 'مدفوعة', 'غير مدفوعة', 'مرتجع', 'تقسيط'];
  static const _tabLabelsViewOnly =
      ['الكل', 'مدفوعة', 'غير مدفوعة', 'مرتجع'];

  List<String> get _tabLabels => widget.mode == InvoiceListMode.viewOnly
      ? _tabLabelsViewOnly
      : _tabLabelsFull;

  bool get _isViewOnly => widget.mode == InvoiceListMode.viewOnly;

  InvoiceListController _listController(BuildContext context) =>
      widget.listController ?? context.read<InvoiceProvider>();

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: _tabLabels.length, vsync: this);
    _search.addListener(() {
      setState(() => _query = _search.text.trim());
      _syncFiltersToProvider();
    });
    _tabs.addListener(() {
      if (!_tabs.indexIsChanging) {
        setState(() {});
        _syncFiltersToProvider();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncFiltersToProvider(initial: true);
    });
    if (widget.openInvoiceIdAfterLoad != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_tryOpenInvoiceAfterLoad());
      });
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _syncFiltersToProvider({bool initial = false}) {
    if (!mounted) return;
    final prov = _listController(context);
    unawaited(
      prov.setFilters(
        tabIndex: _tabs.index,
        sort: _sort,
        query: _query,
      ),
    );
    if (initial && prov.invoices.isEmpty && !prov.isLoading) {
      unawaited(prov.refresh());
    }
  }

  Future<void> _openInvoiceDetails(Invoice inv) async {
    final id = inv.id;
    if (id == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لا يمكن عرض فاتورة بدون رقم')),
      );
      return;
    }
    // على الديسكتوب/التابلت الكبير: التفاصيل تظهر إنلاين في `MasterDetailLayout`.
    // المستخدم يضغط زر "عرض الإيصال" داخل اللوحة للحصول على PDF preview.
    if (context.screenLayout.isWideVariant) {
      setState(() => _selectedInvoiceId = id);
      return;
    }
    // الموبايل والتابلت الصغير: التدفّق الكلاسيكي — PDF preview ثم BottomSheet عند الطلب.
    final full = await _db.getInvoiceById(id);
    if (!mounted) return;
    if (full == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('الفاتورة غير موجودة')),
      );
      return;
    }
    // غيار زيت / غسيل / بيع مباشر / استرجاع: إيصال نوع العمل نفسه الذي يُطبع بعد الحفظ.
    Map<String, dynamic>? order;
    try {
      order = await ReceiptBuilders.linkedOrder(id);
    } catch (e, st) {
      AppLogger.error('Invoices', 'تعذّر جلب بطاقة الخدمة للفاتورة', e, st);
    }
    final balanceFils = await ReceiptBuilders.accountBalanceFilsFor(full);
    final settled = await ReceiptBuilders.cardDebtPaymentFor(order);
    if (!mounted) return;
    if (ReceiptBuilders.kindOf(full, order: order).isWorkSpecific ||
        ReceiptBuilders.isVoucher(full)) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => InvoiceReceiptScreen(
            document: ReceiptBuilders.fromInvoice(
              full,
              order: order,
              accountBalanceFils: balanceFils,
              cardDebtPayment: settled,
            ),
            onOpenDetails: (c) => showInvoiceDetailSheet(c, _db, id),
          ),
        ),
      );
      return;
    }
    final subtotalBeforeDiscount =
        full.items.fold<double>(0, (sum, e) => sum + e.total);
    try {
      if (!mounted) return;
      await SaleReceiptPdf.presentReceipt(
        context,
        invoice: full,
        subtotalBeforeDiscount: subtotalBeforeDiscount,
        onOpenDetailsFromPdf: (pdfCtx) {
          showInvoiceDetailSheet(pdfCtx, _db, id);
        },
      );
    } catch (e, st) {
      AppLogger.error('Invoices', 'فشل عرض إيصال PDF', e, st);
    }
  }

  Future<void> _tryOpenInvoiceAfterLoad() async {
    final targetId = widget.openInvoiceIdAfterLoad;
    if (targetId == null || !mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 280));
    if (!mounted) return;
    final inv = await _db.getInvoiceById(targetId);
    if (!mounted || inv == null) return;
    await _openInvoiceDetails(inv);
  }

  Future<void> _ensureShiftMetaLoaded(List<Invoice> invoices) async {
    final ids = invoices.map((e) => e.workShiftId).whereType<int>().toSet();
    final sig = ids.join(',');
    if (sig == _shiftIdsSig) return;
    _shiftIdsSig = sig;
    if (ids.isEmpty) {
      if (mounted) setState(() => _shiftById = {});
      return;
    }
    final map = await _db.getWorkShiftsMapByIds(ids);
    if (!mounted) return;
    setState(() => _shiftById = map);
  }

  Future<void> _ensureKindsLoaded(List<Invoice> invoices) async {
    final ids = invoices.map((e) => e.id).whereType<int>().toSet();
    final sig = ids.join(',');
    if (sig == _kindIdsSig) return;
    _kindIdsSig = sig;
    Map<int, Map<String, dynamic>> orders = const {};
    try {
      orders = await ReceiptBuilders.linkedOrderKinds(ids);
    } catch (e, st) {
      AppLogger.error('Invoices', 'تعذّر جلب أنواع الفواتير', e, st);
    }
    if (!mounted) return;
    setState(() {
      _kindById = {
        for (final inv in invoices)
          if (inv.id != null)
            inv.id!: ReceiptBuilders.kindOf(inv, order: orders[inv.id]),
      };
      _labelById = {
        for (final e in _kindById.entries)
          e.key: ReceiptBuilders.workLabelOf(e.value, orders[e.key]),
      };
    });
  }

  int _compareShiftKeys(
    int? a,
    int? b,
  ) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    final ta = DateTime.tryParse(
      _shiftById[a]?['openedAt']?.toString() ?? '',
    );
    final tb = DateTime.tryParse(
      _shiftById[b]?['openedAt']?.toString() ?? '',
    );
    if (ta == null && tb == null) return b.compareTo(a);
    if (ta == null) return 1;
    if (tb == null) return -1;
    return tb.compareTo(ta);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isWide = context.screenLayout.isWideVariant;

    // مجموعة معرفات المنتجات من نوع خدمة — تُحسب مرة واحدة لكل rebuild
    // وتُمرر للبطاقات لتقييم زر "ترجيع" بكفاءة O(1) لكل بند.
    final productProvider = context.watch<ProductProvider>();
    final serviceProductIds = <int>{
      for (final p in productProvider.products)
        if (((p['isService'] as num?)?.toInt() ?? 0) == 1)
          if (p['id'] is int) p['id'] as int,
    };

    final listController = _listController(context);
    final listBody = ListenableBuilder(
      listenable: listController,
      builder: (context, _) {
        final provider = listController;
        final all = provider.invoices;
        Future.microtask(() => _ensureShiftMetaLoaded(all));
        Future.microtask(() => _ensureKindsLoaded(all));
        // NestedScrollView: يجعل شريط الإحصاء والبحث يطويان عند التمرير
        // بينما تبقى التبويبات ثابتة في الأعلى (Sticky). عند العودة للأعلى،
        // تعود كل الأقسام طبيعياً.
        return NestedScrollView(
          headerSliverBuilder: (context, innerBoxIsScrolled) => [
            SliverToBoxAdapter(
              child: Column(
                children: [
                  _StatsBar(invoices: all, colorScheme: cs),
                  _SearchSortBar(
                    controller: _search,
                    focusNode: _searchFocus,
                    sort: _sort,
                    onSort: (v) {
                      setState(() => _sort = v);
                      _syncFiltersToProvider();
                    },
                    colorScheme: cs,
                  ),
                ],
              ),
            ),
            SliverPersistentHeader(
              pinned: true,
              delegate: _StickyTabBarDelegate(
                tabBar: _buildTabBar(cs),
                backgroundColor: cs.surface,
              ),
            ),
          ],
          body: TabBarView(
            controller: _tabs,
            physics: const NeverScrollableScrollPhysics(),
            children: List.generate(
              _tabLabels.length,
              (_) => _InvoiceList(
                invoices: all,
                onAdd: _isViewOnly ? null : () => _addInvoice(),
                emptyMessage: _isViewOnly
                    ? 'لا توجد فواتير مرتبطة ببطاقات غيار الزيت'
                    : null,
                hideReturnAction: _isViewOnly,
                isDark: isDark,
                groupByShift: _groupByShift,
                shiftById: _shiftById,
                kindById: _kindById,
                labelById: _labelById,
                compareShiftKeys: _compareShiftKeys,
                dateTimeFmt: _dateTimeFmt,
                onInvoiceTap: _openInvoiceDetails,
                selectedInvoiceId: _selectedInvoiceId,
                serviceProductIds: serviceProductIds,
                onLoadMore: provider.hasMore ? provider.loadMore : null,
                isLoadingMore: provider.isLoadingMore,
                isLoading: provider.isLoading,
              ),
            ),
          ),
        );
      },
    );

    final scaffoldBody = isWide
        ? MasterDetailLayout<int>(
            masterWidth: 480,
            selectedItemId: _selectedInvoiceId ?? -1,
            masterBuilder: (ctx, _) => listBody,
            detailBuilder: (ctx) => Container(
              color: theme.scaffoldBackgroundColor,
              child: InvoiceDetailPanel(
                invoiceId: _selectedInvoiceId,
                db: _db,
                onClose: () => setState(() => _selectedInvoiceId = null),
              ),
            ),
          )
        : listBody;

    final shortcuts = <ShortcutActivator, Intent>{
      const SingleActivator(LogicalKeyboardKey.keyF, control: true):
          const _FocusSearchIntent(),
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
          const _FocusSearchIntent(),
      const SingleActivator(LogicalKeyboardKey.escape):
          const _CloseDetailIntent(),
    };
    if (!_isViewOnly) {
      shortcuts.addAll({
        const SingleActivator(LogicalKeyboardKey.keyN, control: true):
            const _NewInvoiceIntent(),
        const SingleActivator(LogicalKeyboardKey.keyN, meta: true):
            const _NewInvoiceIntent(),
      });
    }

    final actions = <Type, Action<Intent>>{
      _FocusSearchIntent: CallbackAction<_FocusSearchIntent>(
              onInvoke: (_) {
                _searchFocus.requestFocus();
                return null;
              },
            ),
      _CloseDetailIntent: CallbackAction<_CloseDetailIntent>(
        onInvoke: (_) {
          if (_selectedInvoiceId != null) {
            setState(() => _selectedInvoiceId = null);
          }
          return null;
        },
      ),
    };
    if (!_isViewOnly) {
      actions[_NewInvoiceIntent] = CallbackAction<_NewInvoiceIntent>(
        onInvoke: (_) {
          _addInvoice();
          return null;
        },
      );
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Shortcuts(
        shortcuts: shortcuts,
        child: Actions(
          actions: actions,
          child: Focus(
            autofocus: true,
            child: Scaffold(
              backgroundColor: theme.scaffoldBackgroundColor,
              appBar: _buildAppBar(cs),
              body: scaffoldBody,
              floatingActionButton: _buildFAB(cs),
            ),
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(ColorScheme cs) {
    final isPhone = context.screenLayout.isPhoneVariant;
    final isLight = Theme.of(context).brightness == Brightness.light;
    final appBarBg = isLight ? Colors.white : AppColors.primary;
    final appBarFg = isLight ? AppColors.primaryDark : Colors.white;
    final toggleGroup = IconButton(
      icon: Icon(
        _groupByShift ? Icons.view_agenda_rounded : Icons.view_list_rounded,
      ),
      tooltip: _groupByShift
          ? 'عرض مفرد (بدون تجميع بالوردية)'
          : 'تجميع حسب الوردية',
      onPressed: () => setState(() => _groupByShift = !_groupByShift),
    );
    final filterBtn = IconButton(
      icon: const Icon(Icons.filter_list_rounded),
      tooltip: 'تصفية متقدمة',
      onPressed: _showFilterSheet,
    );

    void openCalendar() {
      Navigator.push<void>(
        context,
        MaterialPageRoute<void>(
          builder: (_) => const WorkShiftsCalendarScreen(),
        ),
      );
    }

    void openParked() {
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => const ParkedSalesScreen(),
        ),
      );
    }

    final calendarBtn = IconButton(
      icon: const Icon(Icons.calendar_month_rounded),
      tooltip: 'تقويم الورديات',
      onPressed: openCalendar,
    );
    final parkedBtn = IconButton(
      icon: const Icon(Icons.pause_circle_outline_rounded),
      tooltip: 'فواتير معلّقة مؤقتاً',
      onPressed: openParked,
    );
    final showParked = !_isViewOnly;

    return AppBar(
      backgroundColor: appBarBg,
      foregroundColor: appBarFg,
      iconTheme: const IconThemeData(color: AppColors.accentGold),
      actionsIconTheme: const IconThemeData(color: AppColors.accentGold),
      elevation: 0,
      title: Text(
        widget.appBarTitle ?? 'الفواتير',
        style: TextStyle(
          fontWeight: FontWeight.bold,
          fontSize: 18,
          color: appBarFg,
        ),
      ),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1.2),
        child: Container(
          height: 1.2,
          color: AppColors.accentGold.withValues(alpha: 0.55),
        ),
      ),
      actions: isPhone
          ? [
              // على الهواتف: تجميع + تصفية (الأكثر استخداماً) + قائمة المزيد.
              toggleGroup,
              filterBtn,
              PopupMenuButton<String>(
                tooltip: 'المزيد',
                icon: const Icon(Icons.more_vert_rounded),
                onSelected: (v) {
                  switch (v) {
                    case 'calendar':
                      openCalendar();
                    case 'parked':
                      if (showParked) openParked();
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'calendar',
                    child: Row(
                      children: [
                        Icon(Icons.calendar_month_rounded, size: 20),
                        SizedBox(width: 10),
                        Text('تقويم الورديات'),
                      ],
                    ),
                  ),
                  if (showParked)
                    const PopupMenuItem(
                      value: 'parked',
                      child: Row(
                        children: [
                          Icon(Icons.pause_circle_outline_rounded, size: 20),
                          SizedBox(width: 10),
                          Text('فواتير معلّقة'),
                        ],
                      ),
                    ),
                ],
              ),
            ]
          : [
              toggleGroup,
              calendarBtn,
              if (showParked) parkedBtn,
              filterBtn,
            ],
    );
  }

  Widget _buildTabBar(ColorScheme cs) {
    final narrow = ScreenLayout.of(context).isNarrowWidth;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(
          bottom: BorderSide(
            color: AppColors.accentGold.withValues(alpha: isDark ? 0.45 : 0.35),
          ),
        ),
      ),
      child: TabBar(
        controller: _tabs,
        onTap: (_) => setState(() {}),
        isScrollable: true,
        labelColor: AppColors.accentGold,
        unselectedLabelColor: isDark
            ? cs.onSurfaceVariant
            : AppColors.primaryDark,
        indicatorColor: AppColors.accentGold,
        indicatorWeight: 3,
        labelStyle: TextStyle(
          fontWeight: FontWeight.bold,
          fontSize: narrow ? 12 : 13,
        ),
        unselectedLabelStyle: TextStyle(fontSize: narrow ? 12 : 13),
        tabs: _tabLabels.map((t) => Tab(text: t)).toList(),
      ),
    );
  }

  /// على الهاتف (phoneXS + phoneSM) لا نعرض زر البيع العائم — يشغل زاوية الشاشة فوق القائمة.
  /// يبقى [FloatingActionButton.extended] على التابلت والشاشات العريضة.
  Widget? _buildFAB(ColorScheme cs) {
    if (_isViewOnly) return null;
    final variant = context.screenLayout.layoutVariant;
    final isPhone = variant == DeviceVariant.phoneXS ||
        variant == DeviceVariant.phoneSM;
    if (isPhone) {
      return null;
    }
    return FloatingActionButton.extended(
      onPressed: _addInvoice,
      backgroundColor: cs.primary,
      foregroundColor: cs.onPrimary,
      icon: const Icon(Icons.add_rounded),
      label: const Text('البيع',
          style: TextStyle(fontWeight: FontWeight.bold)),
    );
  }

  void _addInvoice() {
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => const AddInvoiceScreen()));
  }

  void _showFilterSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _FilterSheet(
        currentSort: _sort,
        onApply: (sort) {
          setState(() => _sort = sort);
          Navigator.pop(context);
        },
      ),
    );
  }
}

// ── SliverPersistentHeader Delegate لإبقاء التبويبات ثابتة أعلى الشاشة ───────
class _StickyTabBarDelegate extends SliverPersistentHeaderDelegate {
  _StickyTabBarDelegate({
    required this.tabBar,
    required this.backgroundColor,
  });

  final Widget tabBar;
  final Color backgroundColor;

  @override
  double get minExtent => 48;

  @override
  double get maxExtent => 48;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return Material(
      color: backgroundColor,
      elevation: overlapsContent ? 2 : 0,
      child: tabBar,
    );
  }

  @override
  bool shouldRebuild(covariant _StickyTabBarDelegate oldDelegate) {
    return oldDelegate.tabBar != tabBar ||
        oldDelegate.backgroundColor != backgroundColor;
  }
}

// ── شريط الإحصاء ──────────────────────────────────────────────────────────────
class _StatsBar extends StatelessWidget {
  final List<Invoice> invoices;
  final ColorScheme colorScheme;
  const _StatsBar({required this.invoices, required this.colorScheme});

  @override
  Widget build(BuildContext context) {
    final total   = invoices.fold(0.0, (s, i) => s + i.total);
    final paid = invoices
        .where(
          (i) =>
              !i.isReturned &&
              (i.type == InvoiceType.cash ||
                  i.type == InvoiceType.debtCollection ||
                  i.type == InvoiceType.installmentCollection),
        )
        .fold(0.0, (s, i) => s + i.total);
    final unpaid  = invoices.where((i) => isDebtInvoiceType(i.type) && !i.isReturned).fold(0.0, (s, i) => s + i.total);
    final returns = invoices.where((i) => i.isReturned).fold(0.0, (s, i) => s + i.total);

    final cs = colorScheme;
    final layout = ScreenLayout.of(context);
    final gap = layout.pageHorizontalGap;
    return Container(
      color: cs.surface,
      padding: EdgeInsets.fromLTRB(gap, 12, gap, 12),
      child: LayoutBuilder(
        builder: (context, c) {
          // ثنائي إذا الجهاز هاتف أو إذا اللوحة المعروضة فيها ضيقة
          // (master pane في MasterDetail قد يكون <600dp حتى على الديسكتوب).
          final useTwoByTwo = layout.isPhoneVariant || c.maxWidth < 600;
          if (useTwoByTwo) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _StatChip(
                        label: 'الإجمالي',
                        value: _numFmt.format(total),
                        color: cs.primary,
                        icon: Icons.receipt_long_rounded,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _StatChip(
                        label: 'مدفوعة',
                        value: _numFmt.format(paid),
                        color: AppSemanticColors.success,
                        icon: Icons.check_circle_rounded,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _StatChip(
                        label: 'دين',
                        value: _numFmt.format(unpaid),
                        color: AppSemanticColors.warning,
                        icon: Icons.access_time_rounded,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _StatChip(
                        label: 'مرتجع',
                        value: _numFmt.format(returns),
                        color: cs.error,
                        icon: Icons.reply_rounded,
                      ),
                    ),
                  ],
                ),
              ],
            );
          }
          return Row(
            children: [
              Expanded(
                child: _StatChip(
                  label: 'الإجمالي',
                  value: _numFmt.format(total),
                  color: cs.primary,
                  icon: Icons.receipt_long_rounded,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StatChip(
                  label: 'مدفوعة',
                  value: _numFmt.format(paid),
                  color: AppSemanticColors.success,
                  icon: Icons.check_circle_rounded,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StatChip(
                  label: 'دين',
                  value: _numFmt.format(unpaid),
                  color: AppSemanticColors.warning,
                  icon: Icons.access_time_rounded,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StatChip(
                  label: 'مرتجع',
                  value: _numFmt.format(returns),
                  color: cs.error,
                  icon: Icons.reply_rounded,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  final String label, value;
  final Color color;
  final IconData icon;
  const _StatChip({required this.label, required this.value, required this.color, required this.icon});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryText = isDark ? Colors.white : AppColors.primaryDark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark
              ? AppColors.accentGold.withValues(alpha: 0.35)
              : color.withValues(alpha: 0.35),
          width: 1.2,
        ),
      ),
      child: Column(
        children: [
          Icon(icon, size: 18, color: AppColors.accentGold),
          const SizedBox(height: 3),
          Text(value,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: primaryText,
              ),
              overflow: TextOverflow.ellipsis),
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              color: primaryText.withValues(alpha: 0.82),
            ),
          ),
        ],
      ),
    );
  }
}

// ── شريط البحث والترتيب ───────────────────────────────────────────────────────
class _SearchSortBar extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final String sort;
  final ValueChanged<String> onSort;
  final ColorScheme colorScheme;
  const _SearchSortBar({
    required this.controller,
    required this.focusNode,
    required this.sort,
    required this.onSort,
    required this.colorScheme,
  });

  @override
  Widget build(BuildContext context) {
    final cs = colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final gap = ScreenLayout.of(context).pageHorizontalGap;
    return Container(
      color: cs.surface,
      padding: EdgeInsetsDirectional.fromSTEB(gap, 0, gap, 10),
      child: LayoutBuilder(
        builder: (context, c) {
          final narrow = c.maxWidth < 520;
          final sortBtn = PopupMenuButton<String>(
            initialValue: sort,
            onSelected: onSort,
            tooltip: 'ترتيب',
            icon: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppColors.accentGold.withValues(alpha: 0.55),
                ),
              ),
              child: const Icon(
                Icons.sort_rounded,
                size: 20,
                color: AppColors.primaryDark,
              ),
            ),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'date_desc',   child: Text('الأحدث أولاً')),
              const PopupMenuItem(value: 'date_asc',    child: Text('الأقدم أولاً')),
              const PopupMenuItem(value: 'amount_desc', child: Text('الأعلى مبلغاً')),
              const PopupMenuItem(value: 'amount_asc',  child: Text('الأقل مبلغاً')),
            ],
          );
          final searchField = TextField(
              controller: controller,
              focusNode: focusNode,
              textDirection: TextDirection.rtl,
              decoration: InputDecoration(
                hintText: 'بحث باسم العميل أو رقم الفاتورة أو هاتف العميل...',
                hintStyle: TextStyle(
                  fontSize: 13,
                  color: isDark
                      ? cs.onSurfaceVariant
                      : AppColors.primaryDark.withValues(alpha: 0.68),
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: isDark
                      ? cs.onSurfaceVariant
                      : AppColors.primaryDark.withValues(alpha: 0.72),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                filled: true,
                fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.65),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: AppColors.accentGold.withValues(alpha: 0.45),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: AppColors.accentGold.withValues(alpha: isDark ? 0.4 : 0.28),
                  ),
                ),
                focusedBorder: const OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(12)),
                  borderSide: BorderSide(color: AppColors.accentGold, width: 1.4),
                ),
                suffixIcon: controller.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: controller.clear,
                      )
                    : null,
              ),
            );
          if (narrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                searchField,
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: sortBtn,
                ),
              ],
            );
          }
          return Row(
            children: [
              sortBtn,
              const SizedBox(width: 8),
              Expanded(child: searchField),
            ],
          );
        },
      ),
    );
  }
}

// ── قائمة الفواتير ────────────────────────────────────────────────────────────
class _InvoiceList extends StatelessWidget {
  final List<Invoice> invoices;
  final VoidCallback? onAdd;
  final String? emptyMessage;
  final bool isDark;
  final bool groupByShift;
  final Map<int, Map<String, dynamic>> shiftById;

  /// نوع العمل لكل فاتورة (يُكتب على البطاقة).
  final Map<int, ReceiptKind> kindById;

  /// اسم العمل لكل فاتورة (بطاقة بلا زيت تُسمّى بمحتواها).
  final Map<int, String> labelById;
  final int Function(int? a, int? b) compareShiftKeys;
  final DateFormat dateTimeFmt;
  final Future<void> Function(Invoice) onInvoiceTap;

  /// معرّف الفاتورة المحدّدة حالياً (لتمييز البطاقة بصرياً في وضع Master-Detail).
  /// `null` ⇒ لا توجد فاتورة محدّدة.
  final int? selectedInvoiceId;

  /// مجموعة `product.id` لكل المنتجات من نوع خدمة (`isService=1`)؛
  /// تُمرَّر إلى البطاقات لتقييم زر "ترجيع" بكفاءة O(1) لكل بند.
  final Set<int> serviceProductIds;

  /// إخفاء زر «ترجيع» (مثلاً فواتير تخصص غيار الزيت).
  final bool hideReturnAction;

  final Future<void> Function()? onLoadMore;
  final bool isLoadingMore;
  final bool isLoading;

  const _InvoiceList({
    required this.invoices,
    this.onAdd,
    this.emptyMessage,
    required this.isDark,
    required this.groupByShift,
    required this.shiftById,
    this.kindById = const {},
    this.labelById = const {},
    required this.compareShiftKeys,
    required this.dateTimeFmt,
    required this.onInvoiceTap,
    required this.selectedInvoiceId,
    required this.serviceProductIds,
    this.hideReturnAction = false,
    required this.onLoadMore,
    required this.isLoadingMore,
    required this.isLoading,
  });

  @override
  Widget build(BuildContext context) {
    if (invoices.isEmpty) {
      if (isLoading) {
        return const Center(child: CircularProgressIndicator());
      }
      return _EmptyState(onAdd: onAdd, message: emptyMessage);
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        final cb = onLoadMore;
        if (cb == null) return false;
        if (n.metrics.pixels >= n.metrics.maxScrollExtent - 420) {
          unawaited(cb());
        }
        return false;
      },
      child: _buildList(context),
    );
  }

  Widget _buildList(BuildContext context) {
    final gap = ScreenLayout.of(context).pageHorizontalGap;
    final baseCount = invoices.length;
    final tail = (isLoadingMore ? 1 : 0);

    if (!groupByShift) {
      return ListView.builder(
        padding: EdgeInsetsDirectional.fromSTEB(gap, 12, gap, 100),
        itemCount: baseCount + tail,
        itemBuilder: (_, i) {
          if (i >= baseCount) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          final inv = invoices[i];
          return _InvoiceCard(
            invoice: inv,
            isDark: isDark,
            shiftStaffLabel: _labelFor(inv.workShiftId),
            workKind: inv.id == null ? null : kindById[inv.id],
            workLabel: inv.id == null ? null : labelById[inv.id],
            isSelected: inv.id != null && inv.id == selectedInvoiceId,
            serviceProductIds: serviceProductIds,
            hideReturnAction: hideReturnAction,
            onTap: () => onInvoiceTap(inv),
          );
        },
      );
    }

    /// ترتيب الفواتير كما بعد الفلترة وخيار الترتيب في الشاشة — فقط تفصيل حسب الوردية دون إعادة ترتيب داخل كل وردية.
    final groups = <int?, List<Invoice>>{};
    for (final inv in invoices) {
      groups.putIfAbsent(inv.workShiftId, () => []).add(inv);
    }
    final keys = groups.keys.toList()..sort(compareShiftKeys);
    // Flatten groups إلى قائمة عناصر: [Header, inv, inv, Header, inv...]
    final entries = <Object?>[];
    for (final k in keys) {
      entries.add(k); // shiftId marker for header
      entries.addAll(groups[k]!);
    }
    final itemCount = entries.length + tail;

    return ListView.builder(
      padding: EdgeInsetsDirectional.fromSTEB(gap, 12, gap, 100),
      itemCount: itemCount,
      itemBuilder: (_, i) {
        if (i >= itemCount - tail && isLoadingMore) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (i >= entries.length) return const SizedBox.shrink();
        final e = entries[i];
        if (e == null || e is int) {
          final shiftId = e as int?;
          final list = groups[shiftId] ?? const <Invoice>[];
          return _ShiftSectionHeader(
            shiftId: shiftId,
            shiftRow: shiftId == null ? null : shiftById[shiftId],
            invoiceCount: list.length,
            dateTimeFmt: dateTimeFmt,
            isDark: isDark,
          );
        }
        final inv = e as Invoice;
        return _InvoiceCard(
          invoice: inv,
          isDark: isDark,
          shiftStaffLabel: _labelFor(inv.workShiftId),
          workKind: inv.id == null ? null : kindById[inv.id],
          workLabel: inv.id == null ? null : labelById[inv.id],
          isSelected: inv.id != null && inv.id == selectedInvoiceId,
          serviceProductIds: serviceProductIds,
          hideReturnAction: hideReturnAction,
          onTap: () => onInvoiceTap(inv),
        );
      },
    );
  }

  String? _labelFor(int? shiftId) {
    if (shiftId == null) return null;
    final name = shiftById[shiftId]?['shiftStaffName']?.toString().trim();
    if (name == null || name.isEmpty) return 'وردية #$shiftId';
    return name;
  }
}

class _ShiftSectionHeader extends StatelessWidget {
  final int? shiftId;
  final Map<String, dynamic>? shiftRow;
  final int invoiceCount;
  final DateFormat dateTimeFmt;
  final bool isDark;

  const _ShiftSectionHeader({
    required this.shiftId,
    required this.shiftRow,
    required this.invoiceCount,
    required this.dateTimeFmt,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = Color.alphaBlend(
      cs.primary.withValues(alpha: isDark ? 0.12 : 0.08),
      cs.surface,
    );
    final border = cs.outlineVariant;

    if (shiftId == null) {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 8, top: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: bg,
          border: Border.all(color: border),
        ),
        child: Row(
          children: [
            Icon(
              Icons.help_outline_rounded,
              size: 20,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'بدون وردية — فواتير قديمة أو خارج جلسة وردية ($invoiceCount)',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (shiftRow == null) {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 8, top: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: bg,
          border: Border.all(color: border),
        ),
        child: Text(
          'وردية #$shiftId — تعذر تحميل تفاصيل الوردية ($invoiceCount فاتورة)',
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
      );
    }

    final Map<String, dynamic> row = shiftRow!;
    final name =
        (row['shiftStaffName'] as String?)?.trim().isNotEmpty == true
            ? (row['shiftStaffName'] as String).trim()
            : 'موظف الوردية';
    final opened = DateTime.tryParse(row['openedAt']?.toString() ?? '');
    final closed = row['closedAt'] != null &&
            row['closedAt'].toString().isNotEmpty
        ? DateTime.tryParse(row['closedAt'].toString())
        : null;
    final openS =
        opened != null ? dateTimeFmt.format(opened) : '—';
    final closeS = closed != null
        ? dateTimeFmt.format(closed)
        : 'مفتوحة';

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8, top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: cs.secondary.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.schedule_rounded, size: 20, color: cs.secondary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'وردية #$shiftId — $name',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                ),
              ),
              Text(
                '$invoiceCount فاتورة',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                  color: cs.secondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '$openS  ←  $closeS',
            style: TextStyle(
              fontSize: 12,
              height: 1.3,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _InvoiceCard extends StatelessWidget {
  final Invoice invoice;
  final bool isDark;
  /// اسم موظف الوردية من جدول الورديات (يُعرض على البطاقة).
  final String? shiftStaffLabel;
  final VoidCallback onTap;

  /// وضع التحديد (لـ Master-Detail على الديسكتوب) — يرسم خطاً جانبياً وتغطية ناعمة.
  final bool isSelected;

  /// `product.id` لكل المنتجات من نوع خدمة — يُستعمل لتقييم زر "ترجيع".
  final Set<int> serviceProductIds;

  /// إخفاء زر «ترجيع» (تخصص غيار الزيت).
  final bool hideReturnAction;

  /// نوع العمل (غيار زيت، غسيل…)؛ `null` أو بيع عام = لا علامة.
  final ReceiptKind? workKind;

  /// اسم العمل المكتوب؛ `null` = الاسم القصير للنوع.
  final String? workLabel;

  const _InvoiceCard({
    required this.invoice,
    required this.isDark,
    this.shiftStaffLabel,
    this.workKind,
    this.workLabel,
    required this.onTap,
    required this.serviceProductIds,
    this.hideReturnAction = false,
    this.isSelected = false,
  });

  String get _statusLabel {
    if (invoice.isReturned) return 'مرتجع';
    switch (invoice.type) {
      case InvoiceType.cash:        return 'مدفوعة';
      case InvoiceType.credit:      return 'غير مدفوعة';
      case InvoiceType.installment: return 'تقسيط';
      case InvoiceType.delivery:    return 'توصيل';
      case InvoiceType.debtCollection:
        return 'تحصيل دين';
      case InvoiceType.installmentCollection:
        return 'تسديد قسط';
      case InvoiceType.supplierPayment:
        return 'دفع مورد';
      case InvoiceType.openingDebt:
        return 'رصيد افتتاحي';
    }
  }

  IconData get _typeIcon {
    switch (invoice.type) {
      case InvoiceType.cash:        return Icons.payments_rounded;
      case InvoiceType.credit:      return Icons.credit_score_rounded;
      case InvoiceType.installment: return Icons.calendar_month_rounded;
      case InvoiceType.delivery:    return Icons.local_shipping_rounded;
      case InvoiceType.debtCollection:
        return Icons.account_balance_wallet_rounded;
      case InvoiceType.installmentCollection:
        return Icons.receipt_long_rounded;
      case InvoiceType.supplierPayment:
        return Icons.storefront_outlined;
      case InvoiceType.openingDebt:
        return Icons.history_edu_rounded;
    }
  }

  /// علامة نوع العمل تظهر فقط لأنواع لها إيصال خاص.
  ReceiptKind? get _shownKind {
    final k = workKind;
    return k != null && k.isWorkSpecific ? k : null;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final statusColor = _invoiceStatusColor(invoice, cs);
    final kind = _shownKind;
    final cardRadius = BorderRadius.circular(12);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: isSelected
            ? Color.alphaBlend(
                cs.primary.withValues(alpha: isDark ? 0.18 : 0.10),
                cs.surface,
              )
            : cs.surface,
        borderRadius: cardRadius,
        border: Border.all(
          color: isSelected
              ? AppColors.accentGold
              : AppColors.accentGold.withValues(alpha: isDark ? 0.35 : 0.22),
          width: isSelected ? 1.5 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.05),
            blurRadius: 8, offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: cardRadius,
        child: InkWell(
          borderRadius: cardRadius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                // أيقونة النوع
                Container(
                  width: 46, height: 46,
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    kind == null ? _typeIcon : invoiceWorkKindIcon(kind),
                    color: statusColor,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                // بيانات الفاتورة
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              invoice.customerName,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '${_numFmt.format(invoice.total)} د.ع',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                              color: statusColor,
                            ),
                          ),
                        ],
                      ),
                      if (kind != null) ...[
                        const SizedBox(height: 5),
                        _WorkKindChip(
                          kind: kind,
                          label: workLabel,
                          isDark: isDark,
                        ),
                      ],
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Flexible(
                            fit: FlexFit.loose,
                            child: Text(
                              '#${invoice.id?.toString().padLeft(5, '0') ?? '-----'}',
                              style: TextStyle(
                                fontSize: 11,
                                color: cs.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Container(
                            width: 4,
                            height: 4,
                            decoration: BoxDecoration(
                              color: cs.onSurfaceVariant,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            fit: FlexFit.loose,
                            child: Text(
                              _dateFmt.format(invoice.date),
                              style: TextStyle(
                                fontSize: 11,
                                color: cs.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            fit: FlexFit.loose,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: statusColor.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                _statusLabel,
                                style: TextStyle(
                                  color: statusColor,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (invoice.items.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          '${invoice.items.length} صنف · خصم ${_numFmt.format(invoice.discount)} د.ع',
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (shiftStaffLabel != null) ...[
                        const SizedBox(height: 5),
                        Row(
                          children: [
                            Icon(
                              Icons.badge_outlined,
                              size: 13,
                              color: cs.secondary.withValues(alpha: 0.9),
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                'وردية: $shiftStaffLabel',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: cs.secondary.withValues(alpha: 0.95),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (!hideReturnAction &&
                    _canReturnInvoice(invoice, serviceProductIds))
                  _ReturnActionPill(
                    onPressed: () {
                      Navigator.push<void>(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => ProcessReturnScreen(
                            originalInvoice: invoice,
                          ),
                        ),
                      );
                    },
                  )
                else
                  Icon(
                    Icons.chevron_left_rounded,
                    color: cs.onSurfaceVariant,
                    size: 20,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// أيقونة نوع العمل على بطاقة الفاتورة.
IconData invoiceWorkKindIcon(ReceiptKind kind) => switch (kind) {
  ReceiptKind.oilChange => Icons.oil_barrel_rounded,
  ReceiptKind.carWash => Icons.local_car_wash_rounded,
  ReceiptKind.directSale => Icons.shopping_bag_rounded,
  ReceiptKind.saleReturn => Icons.assignment_return_rounded,
  ReceiptKind.debtPayment => Icons.account_balance_wallet_rounded,
  ReceiptKind.expense => Icons.money_off_rounded,
  ReceiptKind.customerStatement => Icons.person_search_rounded,
  ReceiptKind.supplierStatement => Icons.local_shipping_rounded,
  ReceiptKind.sale => Icons.point_of_sale_rounded,
};

/// علامة صغيرة باسم نوع العمل: «غيار زيت»، «غسيل سيارة»…
class _WorkKindChip extends StatelessWidget {
  const _WorkKindChip({
    required this.kind,
    required this.isDark,
    this.label,
  });

  final ReceiptKind kind;
  final String? label;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final fg = isDark ? AppColors.accentGold : AppColors.primary;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        key: ValueKey('invoice-kind-${kind.name}'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: fg.withValues(alpha: isDark ? 0.16 : 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: fg.withValues(alpha: 0.25)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: Icon(invoiceWorkKindIcon(kind), size: 13, color: fg),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label ?? kind.shortLabel,
                style: TextStyle(
                  color: fg,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// زر إجراء "ترجيع" — يظهر داخل بطاقة الفاتورة عند توفر شرط الإرجاع.
///
/// تصميم compact على نمط ERP — أيقونة + نص قصير بلون `AppSemanticColors.danger`
/// ناعم على خلفية لطيفة. يتفاعل بصرياً عبر `InkWell` (ripple خاص بالزر).
class _ReturnActionPill extends StatelessWidget {
  const _ReturnActionPill({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'إنشاء فاتورة ترجيع لهذه الفاتورة',
      child: Material(
        color: AppSemanticColors.danger.withValues(alpha: 0.10),
        borderRadius: BorderRadius.zero,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.zero,
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.assignment_return_rounded,
                  size: 14,
                  color: AppSemanticColors.danger,
                ),
                SizedBox(width: 4),
                Text(
                  'ترجيع',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppSemanticColors.danger,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── الحالة الفارغة ────────────────────────────────────────────────────────────
class _EmptyState extends StatelessWidget {
  final VoidCallback? onAdd;
  final String? message;
  const _EmptyState({this.onAdd, this.message});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final gap = ScreenLayout.of(context).pageHorizontalGap;
    return LayoutBuilder(
      builder: (context, c) {
        return SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: gap, vertical: 8),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: c.maxHeight),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 90,
                  height: 90,
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: 0.08),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.receipt_long_rounded,
                    size: 44,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'لا توجد فواتير',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  message ??
                      (onAdd != null
                          ? 'أضف أول فاتورة الآن'
                          : 'ستظهر هنا فواتير إقفال بطاقات غيار الزيت'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: cs.onSurfaceVariant,
                    fontSize: 14,
                  ),
                ),
                if (onAdd != null) ...[
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: onAdd,
                    style: FilledButton.styleFrom(
                      backgroundColor: cs.primary,
                      foregroundColor: cs.onPrimary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 12,
                      ),
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppShape.none,
                      ),
                    ),
                    icon: const Icon(Icons.add_rounded),
                    label: const Text(
                      'البيع',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

// ── ورقة الفلتر ───────────────────────────────────────────────────────────────
class _FilterSheet extends StatefulWidget {
  final String currentSort;
  final ValueChanged<String> onApply;
  const _FilterSheet({required this.currentSort, required this.onApply});
  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late String _sort;
  @override
  void initState() { super.initState(); _sort = widget.currentSort; }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor == Colors.transparent
            ? cs.surface
            : Theme.of(context).cardColor,
        borderRadius: AppShape.none,
      ),
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('خيارات الترتيب',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              ...[
                ('date_desc',   'الأحدث أولاً',    Icons.arrow_downward_rounded),
                ('date_asc',    'الأقدم أولاً',     Icons.arrow_upward_rounded),
                ('amount_desc', 'الأعلى مبلغاً',    Icons.trending_up_rounded),
                ('amount_asc',  'الأقل مبلغاً',     Icons.trending_down_rounded),
              ].map((e) {
                final selected = _sort == e.$1;
                return RadioListTile<String>(
                  value: e.$1,
                  groupValue: _sort,
                  onChanged: (v) => setState(() => _sort = v!),
                  activeColor: cs.secondary,
                  title: Row(
                    children: [
                      Icon(
                        e.$3,
                        size: 18,
                        color: selected ? cs.secondary : cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Text(e.$2),
                    ],
                  ),
                );
              }),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => widget.onApply(_sort),
                style: FilledButton.styleFrom(
                  backgroundColor: cs.primary,
                  foregroundColor: cs.onPrimary,
                  shape: const RoundedRectangleBorder(
                    borderRadius: AppShape.none,
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: const Text('تطبيق', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
