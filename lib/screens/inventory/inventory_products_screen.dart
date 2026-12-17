import 'dart:async' show Timer, unawaited;

import 'package:flutter/material.dart';
import '../../services/database_helper.dart';
import '../../services/units/product_units.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../providers/global_barcode_route_bridge.dart';
import '../../widgets/product_media_image.dart';
import '../../providers/inventory_products_provider.dart';
import '../../utils/stock_qty_format.dart';
import '../../services/product_repository.dart';
import '../../services/product_variants_repository.dart';
import '../../theme/design_tokens.dart';
import '../../utils/iraqi_currency_format.dart';
import '../../utils/screen_layout.dart';
import '../../guides/guide_anchor.dart';
import 'add_product_screen.dart';
import 'barcode_labels_screen.dart';
import 'bulk/product_bulk_ui.dart';
import 'export/products_export_sheet.dart';
import 'bulk/product_selection.dart';
import 'product_edit_screen.dart';

final class _AddProductShortcut extends Intent {
  const _AddProductShortcut();
}

final class _FocusSearchShortcut extends Intent {
  const _FocusSearchShortcut();
}

final class _DismissShortcut extends Intent {
  const _DismissShortcut();
}

final class _SelectAllShortcut extends Intent {
  const _SelectAllShortcut();
}

final class _BulkDeleteShortcut extends Intent {
  const _BulkDeleteShortcut();
}

/// اختصار يعمل في وضع التحديد فقط، ولا يأخذ المفتاح من حقل نص مركَّز
/// (Ctrl+A في البحث يبقى لتحديد النص).
class _SelectionKeyAction<T extends Intent> extends Action<T> {
  _SelectionKeyAction(this.enabled, this.run);
  final bool Function() enabled;
  final void Function() run;

  @override
  bool isEnabled(T intent) {
    final f = FocusManager.instance.primaryFocus?.context?.widget;
    return enabled() && f is! EditableText;
  }

  @override
  Object? invoke(T intent) {
    run();
    return null;
  }
}

/// حالة التحديد كما تحتاجها بطاقة المنتج.
class _CardSelect {
  const _CardSelect({
    required this.active,
    required this.isSelected,
    required this.onToggle,
    required this.onStart,
  });
  final bool active;
  final bool Function(int id) isSelected;

  /// [range] = Shift مضغوط.
  final void Function(int id, {required bool range}) onToggle;
  final void Function(int id) onStart;
}

// ── Design tokens ─────────────────────────────────────────────────────────────
const _kGreen = Color(0xFF10B981);
const _kOrange = Color(0xFFF97316);
const _kNavy = Color(0xFF1E3A5F);
const _kBg = Color(0xFFF1F5F9);
const _kCard = Colors.white;
const _kBorder = Color(0xFFE2E8F0);
const _kText1 = Color(0xFF0F172A);
const _kText2 = Color(0xFF64748B);
const _kText3 = Color(0xFF94A3B8);

int _gridCrossAxisCountForWidth(double crossExtent) {
  if (crossExtent < 380) return 2;
  if (crossExtent < 640) return 3;
  if (crossExtent < 920) return 4;
  if (crossExtent < 1180) return 5;
  return 6;
}

// ═════════════════════════════════════════════════════════════════════════════
/// يفتح شاشة تعديل، وإن رجعت true (حفظ أو تحويل إلى لزوجة) تُحدَّث القائمة
/// بالبحث نفسه، فلا يحتاج صاحب المحل إلى إعادة البحث ليرى التغيير.
@visibleForTesting
Future<void> openThenRefreshOnChange(
  BuildContext context,
  Route<bool> route,
  Future<void> Function() refresh,
) async {
  final changed = await Navigator.push<bool>(context, route);
  if (changed == true && context.mounted) await refresh();
}

class InventoryProductsScreen extends StatefulWidget {
  const InventoryProductsScreen({super.key});
  @override
  State<InventoryProductsScreen> createState() =>
      _InventoryProductsScreenState();
}

class _InventoryProductsScreenState extends State<InventoryProductsScreen>
    with SingleTickerProviderStateMixin {
  final _keyword = TextEditingController();
  final _barcode = TextEditingController();
  final _prodCode = TextEditingController();
  final _priceFrom = TextEditingController();
  final _priceTo = TextEditingController();
  final _keywordFn = FocusNode();

  Timer? _keywordDebounce;
  Timer? _barcodeDebounce;
  GlobalBarcodeRouteBridge? _barcodeBridge;

  // filter state
  String _category = 'جميع التصنيفات';
  String _brand = 'جميع الماركات';
  String _status = 'الكل';
  String _sortBy = 'الاسم';
  bool _sortAscending = true;
  bool _advanced = false;

  List<String> _categoryItems = const ['جميع التصنيفات'];
  List<String> _brandItems = const ['جميع الماركات'];

  final ProductRepository _productRepo = ProductRepository();

  /// وضع التحديد والحذف الجماعي (docs/specs/products_bulk_select_study_ar.md).
  final ProductSelection _sel = ProductSelection();
  bool _bulkBusy = false;

  late final AnimationController _animCtrl;
  late final Animation<double> _expandAnim;

  Future<void> _loadCategoryBrandOptions() async {
    try {
      final cats = await _productRepo.listCategoriesForSettings();
      final brs = await _productRepo.listBrandsForSettings();
      if (!mounted) return;
      setState(() {
        _categoryItems = [
          'جميع التصنيفات',
          ...cats
              .map((r) => '${r['name'] ?? ''}'.trim())
              .where((e) => e.isNotEmpty),
        ];
        _brandItems = [
          'جميع الماركات',
          ...brs
              .map((r) => '${r['name'] ?? ''}'.trim())
              .where((e) => e.isNotEmpty),
        ];
        if (!_categoryItems.contains(_category)) {
          _category = 'جميع التصنيفات';
        }
        if (!_brandItems.contains(_brand)) {
          _brand = 'جميع الماركات';
        }
      });
    } catch (_) {
      /* keep defaults */
    }
  }

  void _pushFiltersToProvider() {
    if (!mounted) return;
    final prov = context.read<InventoryProductsProvider>();
    // تغيّرت التصفية: «تحديد الكل» صار يعني منتجات أخرى.
    if (_sel.active && !_sel.isEmpty) setState(_sel.clear);
    final pMin = _parsePriceIqdOptional(_priceFrom);
    final pMax = _parsePriceIqdOptional(_priceTo);
    unawaited(
      prov.setFilters(
        keyword: _keyword.text,
        barcode: _barcode.text,
        productCode: _prodCode.text,
        categoryName: _category,
        brandName: _brand,
        status: _status,
        sortBy: _sortBy,
        sortAscending: _sortAscending,
        priceMinIqd: _advanced ? pMin : null,
        priceMaxIqd: _advanced ? pMax : null,
      ),
    );
  }

  int? _parsePriceIqdOptional(TextEditingController c) {
    final t = c.text.replaceAll(',', '').trim();
    if (t.isEmpty) return null;
    final v = int.tryParse(t);
    if (v == null || v < 0) return null;
    return v;
  }

  void _scheduleKeywordDebounced() {
    _keywordDebounce?.cancel();
    _keywordDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      _pushFiltersToProvider();
    });
  }

  void _scheduleBarcodeDebounced() {
    _barcodeDebounce?.cancel();
    _barcodeDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      _pushFiltersToProvider();
    });
  }

  void _applyKeywordImmediateFromEnter() {
    _keywordDebounce?.cancel();
    _pushFiltersToProvider();
  }

  void _applyBarcodeImmediateFromScan() {
    _barcodeDebounce?.cancel();
    _pushFiltersToProvider();
  }

  int _activeFilterCount() {
    int n = 0;
    if (_keyword.text.trim().isNotEmpty) n++;
    if (_barcode.text.trim().isNotEmpty) n++;
    if (_advanced && _prodCode.text.trim().isNotEmpty) n++;
    if (_advanced &&
        (_parsePriceIqdOptional(_priceFrom) != null ||
            _parsePriceIqdOptional(_priceTo) != null)) {
      n++;
    }
    if (_category != 'جميع التصنيفات') n++;
    if (_brand != 'جميع الماركات') n++;
    if (_status != 'الكل') n++;
    return n;
  }

  bool get _hasAnyFilter => _activeFilterCount() > 0;

  Future<bool> _onGlobalBarcode(String raw) async {
    final code = raw.trim();
    if (code.isEmpty) return false;
    if (!mounted) return true;
    _barcode.text = code;
    _applyBarcodeImmediateFromScan();
    return true;
  }

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _expandAnim = CurvedAnimation(
      parent: _animCtrl,
      curve: Curves.easeOutCubic,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final bridge = context.read<GlobalBarcodeRouteBridge>();
      _barcodeBridge = bridge;
      bridge.setBarcodePriorityHandler(this, _onGlobalBarcode);
    });
    unawaited(_loadCategoryBrandOptions());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        context.read<InventoryProductsProvider>().refresh(seedIfEmpty: true),
      );
    });
    _barcode.addListener(_scheduleBarcodeDebounced);
    _prodCode.addListener(() {
      if (_advanced) _pushFiltersToProvider();
    });
    _priceFrom.addListener(() {
      if (_advanced) _pushFiltersToProvider();
    });
    _priceTo.addListener(() {
      if (_advanced) _pushFiltersToProvider();
    });
  }

  @override
  void dispose() {
    _keywordDebounce?.cancel();
    _barcodeDebounce?.cancel();
    _animCtrl.dispose();
    _keyword.dispose();
    _barcode.dispose();
    _prodCode.dispose();
    _priceFrom.dispose();
    _priceTo.dispose();
    _keywordFn.dispose();
    _barcodeBridge?.clearBarcodePriorityHandler(this);
    super.dispose();
  }

  void _toggleAdvanced() {
    setState(() => _advanced = !_advanced);
    _advanced ? _animCtrl.forward() : _animCtrl.reverse();
    if (_advanced) {
      _pushFiltersToProvider();
    }
  }

  void _clearFilters() {
    _keywordDebounce?.cancel();
    _barcodeDebounce?.cancel();
    setState(() {
      _keyword.clear();
      _barcode.clear();
      _prodCode.clear();
      _priceFrom.clear();
      _priceTo.clear();
      _category = 'جميع التصنيفات';
      _brand = 'جميع الماركات';
      _status = 'الكل';
    });
    _pushFiltersToProvider();
  }

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  void _startSelection([int? id]) => setState(() => _sel.start(id));

  void _exitSelection() => setState(_sel.exit);

  void _toggleSelected(int id, {required bool range}) {
    final order = [
      for (final p in context.read<InventoryProductsProvider>().items)
        if ((p['id'] as num?) != null) (p['id'] as num).toInt(),
    ];
    setState(() => range ? _sel.selectRange(id, order) : _sel.toggle(id));
  }

  void _toggleSelectAll() {
    final total = context.read<InventoryProductsProvider>().matchedTotal;
    setState(() {
      if (!_sel.active) _sel.start();
      _sel.allChecked(total) ? _sel.clear() : _sel.selectAll();
    });
  }

  /// طباعة/تصدير المحدد بترتيب القائمة (docs/specs/products_export_plan_ar.md).
  Future<void> _exportSelected() async {
    if (_sel.isEmpty) return;
    final prov = context.read<InventoryProductsProvider>();
    final all = _sel.allMatching;
    final order = [
      for (final p in prov.items)
        if ((p['id'] as num?) != null) (p['id'] as num).toInt(),
    ];
    await showProductsExportSheet(
      context,
      count: _sel.count(prov.matchedTotal),
      scopeLabel: 'المحدد',
      resolveIds: () async {
        final ids = await _sel.resolve(prov.matchingIds);
        if (all) return ids;
        // المحدد يدوياً بترتيب القائمة لا بترتيب النقر.
        final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
        ids.sort((a, b) => (rank[a] ?? 1 << 30).compareTo(rank[b] ?? 1 << 30));
        return ids;
      },
    );
  }

  /// بلا تحديد: كل ما يطابق البحث والتصفية الحالية.
  Future<void> _exportAllMatching() async {
    final prov = context.read<InventoryProductsProvider>();
    await showProductsExportSheet(
      context,
      count: prov.matchedTotal,
      scopeLabel: 'القائمة الحالية',
      resolveIds: prov.matchingIds,
    );
  }

  /// حذف المحدد (أو استرجاعه في تصفية «معطّل») مع التأكيد والتراجع.
  Future<void> _runBulkAction() async {
    if (_bulkBusy || _sel.isEmpty) return;
    final prov = context.read<InventoryProductsProvider>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _bulkBusy = true);
    try {
      final ids = await _sel.resolve(prov.matchingIds);
      if (ids.isEmpty || !mounted) return;
      final restore = prov.showingHidden;
      var target = ids;
      if (!restore) {
        final impact = await _productRepo.bulkDeleteImpact(ids);
        if (!mounted) return;
        final c = await confirmBulkDelete(context, impact);
        if (!c.ok) return;
        if (c.keepStocked) {
          target = [
            for (final id in ids)
              if (!impact.withStockIds.contains(id)) id,
          ];
        }
      }
      final n = await _productRepo.setProductsActiveBulk(
        target,
        active: restore,
      );
      if (!mounted) return;
      setState(_sel.exit);
      await prov.refresh();
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 10),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.all(16),
          content: Text(
            restore
                ? 'استُرجع ${IraqiCurrencyFormat.formatInt(n)} منتجاً'
                : 'حُذف ${IraqiCurrencyFormat.formatInt(n)} منتجاً',
          ),
          action: SnackBarAction(
            label: 'تراجع',
            textColor: AppColors.accentGold,
            onPressed: () async {
              await _productRepo.setProductsActiveBulk(
                target,
                active: !restore,
              );
              await prov.refresh();
            },
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('تعذّر تنفيذ العملية: $e'),
          backgroundColor: Colors.red.shade700,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _bulkBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final layout = context.screenLayout;
    final bg = _isDark ? AppColors.primaryDark : _kBg;
    final surface = _isDark ? AppColors.primary : _kCard;
    final text1 = _isDark ? Colors.white : _kText1;
    final text2 = _isDark ? Colors.white70 : _kText2;
    final border = _isDark ? AppGlass.stroke : _kBorder;

    return PopScope(
      // زر الرجوع في الهاتف يلغي التحديد أولاً بدل أن يغلق الشاشة.
      canPop: !_sel.active,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _sel.active) _exitSelection();
      },
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          backgroundColor: bg,
          appBar: _sel.active
              ? ProductSelectionBar(
                  selected: _sel.count(
                    context.watch<InventoryProductsProvider>().matchedTotal,
                  ),
                  matchedTotal: context
                      .watch<InventoryProductsProvider>()
                      .matchedTotal,
                  allChecked: _sel.allChecked(
                    context.watch<InventoryProductsProvider>().matchedTotal,
                  ),
                  showingHidden: context
                      .watch<InventoryProductsProvider>()
                      .showingHidden,
                  busy: _bulkBusy,
                  onClose: _exitSelection,
                  onToggleAll: _toggleSelectAll,
                  onAction: () => unawaited(_runBulkAction()),
                  onExport: () => unawaited(_exportSelected()),
                )
              : AppBar(
                  backgroundColor: bg,
                  foregroundColor: text1,
                  elevation: 0,
                  iconTheme: IconThemeData(color: text1),
                  actionsIconTheme: const IconThemeData(
                    color: AppColors.accentGold,
                  ),
                  title: GuideAnchor(
                    id: OilGuideAnchors.productListTitle,
                    child: Text(
                      'إدارة المنتجات',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: text1,
                      ),
                    ),
                  ),
                  actions: [
                    PopupMenuButton<String>(
                      tooltip: 'المزيد',
                      icon: const Icon(
                        Icons.more_horiz_rounded,
                        color: AppColors.accentGold,
                      ),
                      onSelected: (v) async {
                        if (v == 'export_list') {
                          await _exportAllMatching();
                          return;
                        }
                        if (v == 'print_barcodes') {
                          await Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const BarcodeLabelsScreen(),
                            ),
                          );
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'export_list',
                          child: Row(
                            children: [
                              Icon(Icons.print_rounded, size: 18),
                              SizedBox(width: 10),
                              Text('طباعة / تصدير القائمة'),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'print_barcodes',
                          child: Row(
                            children: [
                              Icon(Icons.qr_code_rounded, size: 18),
                              SizedBox(width: 10),
                              Text('طباعة ملصقات باركود'),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (!layout.isNarrowWidth) const SizedBox(width: 4),
                    if (!layout.isNarrowWidth)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 12),
                        child: GuideAnchor(
                          id: OilGuideAnchors.productListAddCta,
                          child: ElevatedButton.icon(
                            onPressed: () async {
                              final products = context
                                  .read<InventoryProductsProvider>();
                              final messenger = ScaffoldMessenger.of(context);
                              final saved = await Navigator.push<bool>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => const AddProductScreen(),
                                ),
                              );
                              if (!mounted) return;
                              if (saved == true) {
                                await products.refresh();
                                if (!mounted) return;
                                messenger.showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'تم حفظ المنتج وتحديث القائمة',
                                    ),
                                    backgroundColor: _kGreen,
                                    behavior: SnackBarBehavior.floating,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.zero,
                                    ),
                                    margin: EdgeInsets.all(16),
                                  ),
                                );
                              }
                            },
                            icon: const Icon(Icons.add_rounded, size: 16),
                            label: const Text(
                              '+ منتج جديد',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.accentGold,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              elevation: 0,
                            ),
                          ),
                        ),
                      )
                    else
                      GuideAnchor(
                        id: OilGuideAnchors.productListAddCta,
                        child: IconButton(
                          tooltip: 'منتج جديد',
                          icon: const Icon(
                            Icons.add_circle_rounded,
                            color: AppColors.accentGold,
                          ),
                          onPressed: () {
                            Navigator.push<void>(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const AddProductScreen(),
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
          body: Shortcuts(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.keyN, control: true):
                  _AddProductShortcut(),
              SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _FocusSearchShortcut(),
              SingleActivator(LogicalKeyboardKey.escape): _DismissShortcut(),
              SingleActivator(LogicalKeyboardKey.keyA, control: true):
                  _SelectAllShortcut(),
              SingleActivator(LogicalKeyboardKey.delete): _BulkDeleteShortcut(),
            },
            child: Actions(
              actions: <Type, Action<Intent>>{
                _SelectAllShortcut: _SelectionKeyAction<_SelectAllShortcut>(
                  () => _sel.active,
                  () {
                    final total = context
                        .read<InventoryProductsProvider>()
                        .matchedTotal;
                    if (!_sel.allChecked(total)) setState(_sel.selectAll);
                  },
                ),
                _BulkDeleteShortcut: _SelectionKeyAction<_BulkDeleteShortcut>(
                  () => _sel.active && !_sel.isEmpty && !_bulkBusy,
                  () => unawaited(_runBulkAction()),
                ),
                _AddProductShortcut: CallbackAction<_AddProductShortcut>(
                  onInvoke: (_) {
                    Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const AddProductScreen(),
                      ),
                    );
                    return null;
                  },
                ),
                _FocusSearchShortcut: CallbackAction<_FocusSearchShortcut>(
                  onInvoke: (_) {
                    _keywordFn.requestFocus();
                    return null;
                  },
                ),
                _DismissShortcut: CallbackAction<_DismissShortcut>(
                  onInvoke: (_) {
                    if (_sel.active) {
                      _exitSelection();
                      return null;
                    }
                    if (_keyword.text.isNotEmpty) {
                      _keyword.clear();
                    } else {
                      _barcode.clear();
                    }
                    _keywordDebounce?.cancel();
                    _barcodeDebounce?.cancel();
                    _pushFiltersToProvider();
                    FocusManager.instance.primaryFocus?.unfocus();
                    return null;
                  },
                ),
              },
              child: Consumer<InventoryProductsProvider>(
                builder: (context, provider, _) {
                  final filtered = provider.items;
                  final matched = provider.matchedTotal;
                  final catalogTotal = provider.catalogTotal;
                  return NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (!provider.hasMore) return false;
                      if (provider.isLoadingMore) return false;
                      if (n.metrics.pixels >= n.metrics.maxScrollExtent - 420) {
                        unawaited(provider.loadMore());
                      }
                      return false;
                    },
                    child: CustomScrollView(
                      slivers: [
                        SliverToBoxAdapter(
                          child: _SearchCard(
                            keyword: _keyword,
                            keywordFn: _keywordFn,
                            barcode: _barcode,
                            prodCode: _prodCode,
                            priceFrom: _priceFrom,
                            priceTo: _priceTo,
                            category: _category,
                            brand: _brand,
                            categoryItems: _categoryItems,
                            brandItems: _brandItems,
                            status: _status,
                            advanced: _advanced,
                            expandAnim: _expandAnim,
                            surface: surface,
                            text1: text1,
                            text2: text2,
                            border: border,
                            isDark: _isDark,
                            keywordSearching: provider.isLoading,
                            showClearFiltersChip: _hasAnyFilter,
                            activeFiltersCount: _activeFilterCount(),
                            onKeywordChanged: () {
                              if (mounted) setState(() {});
                              _scheduleKeywordDebounced();
                            },
                            onKeywordSubmitImmediate:
                                _applyKeywordImmediateFromEnter,
                            onCategoryChanged: (v) {
                              setState(() => _category = v);
                              _pushFiltersToProvider();
                            },
                            onBrandChanged: (v) {
                              setState(() => _brand = v);
                              _pushFiltersToProvider();
                            },
                            onStatusChanged: (v) {
                              setState(() => _status = v);
                              _pushFiltersToProvider();
                            },
                            onClear: _clearFilters,
                            onToggleAdvanced: _toggleAdvanced,
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: _ResultsHeader(
                            onSelect: _startSelection,
                            shownCount: filtered.length,
                            matchedTotal: matched,
                            catalogTotal: catalogTotal,
                            sortBy: _sortBy,
                            sortAscending: _sortAscending,
                            surface: surface,
                            text1: text1,
                            text2: text2,
                            border: border,
                            isDark: _isDark,
                            onSortChanged: (v) {
                              setState(() => _sortBy = v);
                              _pushFiltersToProvider();
                            },
                            onSortDirectionToggle: () {
                              setState(() => _sortAscending = !_sortAscending);
                              _pushFiltersToProvider();
                            },
                          ),
                        ),
                        if (filtered.isEmpty && provider.isLoading)
                          SliverPadding(
                            padding: EdgeInsetsDirectional.fromSTEB(
                              layout.pageHorizontalGap,
                              10,
                              layout.pageHorizontalGap,
                              24,
                            ),
                            sliver: SliverLayoutBuilder(
                              builder: (context, c) {
                                final n = _gridCrossAxisCountForWidth(
                                  c.crossAxisExtent,
                                );
                                return SliverGrid(
                                  gridDelegate:
                                      SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: n,
                                        mainAxisSpacing: 10,
                                        crossAxisSpacing: 10,
                                        childAspectRatio: 1.0,
                                      ),
                                  delegate: SliverChildBuilderDelegate(
                                    (context, i) => _ProductCardSkeleton(
                                      surface: surface,
                                      border: border,
                                      text2: text2,
                                    ),
                                    childCount: n * 2,
                                  ),
                                );
                              },
                            ),
                          )
                        else if (filtered.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: _ProductsEmptyBlock(
                              isDark: _isDark,
                              catalogTotal: catalogTotal,
                              matchedTotal: matched,
                              onClearFilters: _clearFilters,
                              onAddFirst: () {
                                Navigator.push<void>(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => const AddProductScreen(),
                                  ),
                                );
                              },
                            ),
                          )
                        else
                          SliverPadding(
                            padding: EdgeInsetsDirectional.fromSTEB(
                              layout.pageHorizontalGap,
                              10,
                              layout.pageHorizontalGap,
                              80,
                            ),
                            sliver: _ProductGridSliver(
                              products: filtered,
                              select: _CardSelect(
                                active: _sel.active,
                                isSelected: _sel.isSelected,
                                onToggle: _toggleSelected,
                                onStart: _startSelection,
                              ),
                              isLoadingMore: provider.isLoadingMore,
                              surface: surface,
                              text1: text1,
                              text2: text2,
                              border: border,
                              isDark: _isDark,
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// PRODUCT GRID
// ══════════════════════════════════════════════════════════════════════════════
class _ProductGridSliver extends StatelessWidget {
  const _ProductGridSliver({
    required this.products,
    required this.select,
    required this.isLoadingMore,
    required this.surface,
    required this.text1,
    required this.text2,
    required this.border,
    required this.isDark,
  });

  final List<Map<String, dynamic>> products;
  final _CardSelect select;
  final bool isLoadingMore;
  final Color surface;
  final Color text1;
  final Color text2;
  final Color border;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final n = _gridCrossAxisCountForWidth(constraints.crossAxisExtent);
        return SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: n,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.0,
          ),
          delegate: SliverChildBuilderDelegate((context, i) {
            if (i >= products.length) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: CircularProgressIndicator(),
                ),
              );
            }
            return _ProductCard(
              product: products[i],
              select: select,
              surface: surface,
              text1: text1,
              text2: text2,
              border: border,
              isDark: isDark,
            );
          }, childCount: products.length + (isLoadingMore ? 1 : 0)),
        );
      },
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// SEARCH CARD
// ══════════════════════════════════════════════════════════════════════════════
class _SearchCard extends StatelessWidget {
  const _SearchCard({
    required this.keyword,
    required this.keywordFn,
    required this.barcode,
    required this.prodCode,
    required this.priceFrom,
    required this.priceTo,
    required this.category,
    required this.brand,
    required this.categoryItems,
    required this.brandItems,
    required this.status,
    required this.advanced,
    required this.keywordSearching,
    required this.showClearFiltersChip,
    required this.activeFiltersCount,
    required this.expandAnim,
    required this.surface,
    required this.text1,
    required this.text2,
    required this.border,
    required this.isDark,
    required this.onKeywordChanged,
    required this.onKeywordSubmitImmediate,
    required this.onCategoryChanged,
    required this.onBrandChanged,
    required this.onStatusChanged,
    required this.onClear,
    required this.onToggleAdvanced,
  });

  final TextEditingController keyword;
  final FocusNode keywordFn;
  final TextEditingController barcode;
  final TextEditingController prodCode;
  final TextEditingController priceFrom;
  final TextEditingController priceTo;
  final List<String> categoryItems;
  final List<String> brandItems;
  final String category;
  final String brand;
  final String status;
  final bool advanced;
  final bool keywordSearching;
  final bool showClearFiltersChip;
  final int activeFiltersCount;
  final Animation<double> expandAnim;
  final Color surface;
  final Color text1;
  final Color text2;
  final Color border;
  final bool isDark;
  final VoidCallback onKeywordChanged;
  final VoidCallback onKeywordSubmitImmediate;
  final ValueChanged<String> onCategoryChanged;
  final ValueChanged<String> onBrandChanged;
  final ValueChanged<String> onStatusChanged;
  final VoidCallback onClear;
  final VoidCallback onToggleAdvanced;

  static const List<String> _statusItems = [
    'الكل',
    'نشط',
    'مخزون منخفض',
    'نفذ من المخزون',
    'معطّل',
  ];

  @override
  Widget build(BuildContext context) {
    final layout = context.screenLayout;
    return Container(
      margin: EdgeInsetsDirectional.fromSTEB(
        layout.pageHorizontalGap,
        14,
        layout.pageHorizontalGap,
        14,
      ),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? AppColors.accentGold.withValues(alpha: 0.3)
              : AppColors.accentGold.withValues(alpha: 0.5),
          width: 1.5,
        ),
        boxShadow: isDark
            ? [
                BoxShadow(
                  color: AppGlass.goldGlow,
                  blurRadius: 12,
                  spreadRadius: -2,
                ),
              ]
            : [
                BoxShadow(
                  color: AppColors.accentGold.withValues(alpha: 0.1),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(4, 6, 12, 6),
            child: Row(
              children: [
                Expanded(child: _keyword()),
                IconButton(
                  tooltip: advanced ? 'إخفاء التصفية' : 'إظهار التصفية',
                  onPressed: onToggleAdvanced,
                  visualDensity: VisualDensity.compact,
                  icon: AnimatedRotation(
                    turns: advanced ? 0.5 : 0,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: activeFiltersCount > 0
                          ? AppColors.accentGold
                          : text2,
                    ),
                  ),
                ),
              ],
            ),
          ),
          ClipRect(
            child: SizeTransition(
              sizeFactor: expandAnim,
              axisAlignment: -1,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LayoutBuilder(
                      builder: (_, c) {
                        final wide = c.maxWidth > 520;
                        final categoryField = _pickDropdownWide(
                          categoryItems,
                          category,
                          'التصنيف',
                          onCategoryChanged,
                        );
                        final brandField = _pickDropdownWide(
                          brandItems,
                          brand,
                          'الماركة',
                          onBrandChanged,
                        );
                        if (wide) {
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: categoryField),
                              const SizedBox(width: 12),
                              Expanded(child: brandField),
                            ],
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            categoryField,
                            const SizedBox(height: 10),
                            brandField,
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 10),
                    _barcodeField(),
                    const SizedBox(height: 10),
                    _statusDropdown(),
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (_, c) {
                        final wide = c.maxWidth > 580;
                        if (wide) {
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: _prod()),
                              const SizedBox(width: 12),
                              Expanded(child: _advancedPrice()),
                            ],
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _prod(),
                            const SizedBox(height: 10),
                            _advancedPrice(),
                          ],
                        );
                      },
                    ),
                    if (showClearFiltersChip) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: onClear,
                          child: Text(
                            activeFiltersCount > 0
                                ? 'إلغاء الفلتر ($activeFiltersCount)'
                                : 'إلغاء الفلتر',
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _keyword() {
    final fill = isDark
        ? Colors.white.withValues(alpha: 0.05)
        : const Color(0xFFF8FAFC);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: keyword,
      builder: (context, val, _) {
        return SizedBox(
          height: 40,
          child: TextField(
            controller: keyword,
            focusNode: keywordFn,
            keyboardType: TextInputType.text,
            textAlign: TextAlign.right,
            textDirection: TextDirection.rtl,
            textInputAction: TextInputAction.search,
            style: TextStyle(fontSize: 13, color: text1),
            onChanged: (_) => onKeywordChanged(),
            onSubmitted: (_) => onKeywordSubmitImmediate(),
            decoration: InputDecoration(
              hintText: 'ادخل الاسم أو الكود أو الباركود',
              hintStyle: TextStyle(fontSize: 12, color: text2),
              filled: true,
              fillColor: fill,
              isDense: true,
              prefixIcon: keywordSearching
                  ? Padding(
                      padding: const EdgeInsets.all(11),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: text2.withValues(alpha: 0.7),
                        ),
                      ),
                    )
                  : Icon(Icons.search_rounded, size: 16, color: text2),
              suffixIcon: val.text.isNotEmpty
                  ? IconButton(
                      tooltip: 'مسح',
                      padding: EdgeInsets.zero,
                      onPressed: () {
                        keyword.clear();
                        onKeywordChanged();
                      },
                      icon: const Icon(Icons.clear_rounded, size: 18),
                    )
                  : null,
              contentPadding: const EdgeInsetsDirectional.only(
                start: 8,
                end: 8,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: isDark
                      ? AppColors.accentGold.withValues(alpha: 0.1)
                      : border,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(
                  color: AppColors.accentGold,
                  width: 1.5,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _pickDropdownWide(
    List<String> items,
    String value,
    String label,
    ValueChanged<String> onChanged,
  ) {
    if (items.where((e) => e.trim().isNotEmpty).length > 8) {
      return _AutocompletePick(
        label: label,
        value: value,
        options: items,
        text1: text1,
        text2: text2,
        border: border,
        isDark: isDark,
        onPick: onChanged,
      );
    }
    return _SearchDropdownCore(
      label: label,
      value: value,
      items: items,
      onChanged: onChanged,
      text1: text1,
      text2: text2,
      border: border,
      isDark: isDark,
    );
  }

  Widget _statusDropdown() {
    final fill = isDark
        ? Colors.white.withValues(alpha: 0.05)
        : const Color(0xFFF8FAFC);
    Color dot(String s) => switch (s) {
      'نشط' => _kGreen,
      'مخزون منخفض' => _kOrange,
      'نفذ من المخزون' => Colors.red.shade700,
      'معطّل' => _kText3,
      _ => Colors.transparent,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'الحالة',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: text2,
          ),
        ),
        const SizedBox(height: 5),
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: fill,
            border: Border.all(
              color: isDark
                  ? AppColors.accentGold.withValues(alpha: 0.2)
                  : border,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: _statusItems.contains(status) ? status : 'الكل',
              isExpanded: true,
              isDense: true,
              icon: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: text2,
              ),
              style: TextStyle(fontSize: 12, color: text1),
              selectedItemBuilder: (ctx) => _statusItems
                  .map(
                    (s) => Align(
                      alignment: Alignment.centerRight,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Flexible(
                            child: Text(s, overflow: TextOverflow.ellipsis),
                          ),
                          const SizedBox(width: 8),
                          if (dot(s) != Colors.transparent)
                            Padding(
                              padding: const EdgeInsetsDirectional.only(end: 2),
                              child: Container(
                                width: 9,
                                height: 9,
                                decoration: BoxDecoration(
                                  color: dot(s),
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  )
                  .toList(),
              items: _statusItems
                  .map(
                    (s) => DropdownMenuItem<String>(
                      value: s,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text(s),
                          const SizedBox(width: 10),
                          if (dot(s) != Colors.transparent)
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: dot(s),
                                shape: BoxShape.circle,
                              ),
                            ),
                        ],
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (v) {
                if (v != null) onStatusChanged(v);
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _barcodeField() {
    final fill = isDark
        ? Colors.white.withValues(alpha: 0.05)
        : const Color(0xFFF8FAFC);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'باركود',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: text2,
          ),
        ),
        const SizedBox(height: 5),
        SizedBox(
          height: 40,
          child: TextField(
            controller: barcode,
            keyboardType: TextInputType.text,
            textAlign: TextAlign.right,
            textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 13, color: text1),
            decoration: InputDecoration(
              hintText: 'مسح أو الكتابة',
              hintStyle: TextStyle(fontSize: 11, color: text2),
              filled: true,
              fillColor: fill,
              isDense: true,
              suffixIcon: Icon(
                Icons.qr_code_rounded,
                size: 18,
                color: text2.withValues(alpha: 0.8),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: isDark
                      ? AppColors.accentGold.withValues(alpha: 0.2)
                      : border,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(
                  color: AppColors.accentGold,
                  width: 1.5,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _prod() => _SearchFieldCore(
    controller: prodCode,
    hint: '',
    label: 'كود المنتج',
    icon: Icons.tag_rounded,
    text1: text1,
    text2: text2,
    border: border,
    isDark: isDark,
  );

  Widget _advancedPrice() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          'نطاق سعر البيع (دينار)',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: text2,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: _SearchFieldCore(
                controller: priceTo,
                hint: 'إلى',
                label: '',
                icon: null,
                text1: text1,
                text2: text2,
                border: border,
                isDark: isDark,
                keyboard: TextInputType.number,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text('-', style: TextStyle(color: text2)),
            ),
            Expanded(
              child: _SearchFieldCore(
                controller: priceFrom,
                hint: 'من',
                label: '',
                icon: null,
                text1: text1,
                text2: text2,
                border: border,
                isDark: isDark,
                keyboard: TextInputType.number,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SearchFieldCore extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final String label;
  final IconData? icon;
  final Color text1;
  final Color text2;
  final Color border;
  final bool isDark;
  final TextInputType keyboard;

  const _SearchFieldCore({
    required this.controller,
    required this.hint,
    required this.label,
    required this.icon,
    required this.text1,
    required this.text2,
    required this.border,
    required this.isDark,
    this.keyboard = TextInputType.text,
  });

  @override
  Widget build(BuildContext context) {
    final fill = isDark
        ? Colors.white.withValues(alpha: 0.05)
        : const Color(0xFFF8FAFC);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label.isNotEmpty) ...[
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: text2,
            ),
          ),
          const SizedBox(height: 5),
        ],
        SizedBox(
          height: 40,
          child: TextField(
            controller: controller,
            keyboardType: keyboard,
            textAlign: TextAlign.right,
            textDirection: TextDirection.rtl,
            style: TextStyle(fontSize: 13, color: text1),
            decoration: InputDecoration(
              hintText: hint.isEmpty ? null : hint,
              hintStyle: TextStyle(fontSize: 12, color: text2),
              prefixIcon: icon != null
                  ? Icon(icon, size: 16, color: text2)
                  : null,
              filled: true,
              fillColor: fill,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: isDark
                      ? AppColors.accentGold.withValues(alpha: 0.2)
                      : border,
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: isDark
                      ? AppColors.accentGold.withValues(alpha: 0.2)
                      : border,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(
                  color: AppColors.accentGold,
                  width: 1.5,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SearchDropdownCore extends StatelessWidget {
  final String label;
  final String value;
  final List<String> items;
  final ValueChanged<String> onChanged;
  final Color text1;
  final Color text2;
  final Color border;
  final bool isDark;

  const _SearchDropdownCore({
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
    required this.text1,
    required this.text2,
    required this.border,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final fill = isDark
        ? Colors.white.withValues(alpha: 0.05)
        : const Color(0xFFF8FAFC);
    final v = items.contains(value) ? value : items.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: text2,
          ),
        ),
        const SizedBox(height: 5),
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: fill,
            border: Border.all(
              color: isDark
                  ? AppColors.accentGold.withValues(alpha: 0.2)
                  : border,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: v,
              isExpanded: true,
              isDense: true,
              icon: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: text2,
              ),
              style: TextStyle(fontSize: 12, color: text1),
              items: items
                  .map(
                    (it) => DropdownMenuItem(
                      value: it,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text(it),
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (s) => s != null ? onChanged(s) : null,
            ),
          ),
        ),
      ],
    );
  }
}

class _AutocompletePick extends StatelessWidget {
  const _AutocompletePick({
    required this.label,
    required this.value,
    required this.options,
    required this.onPick,
    required this.text1,
    required this.text2,
    required this.border,
    required this.isDark,
  });
  final String label;
  final String value;
  final List<String> options;
  final ValueChanged<String> onPick;
  final Color text1;
  final Color text2;
  final Color border;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final fill = isDark
        ? Colors.white.withValues(alpha: 0.05)
        : const Color(0xFFF8FAFC);
    final v = options.where((o) => o == value).isNotEmpty
        ? value
        : options.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: text2,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.manage_search_rounded,
              size: 14,
              color: text2.withValues(alpha: 0.7),
            ),
          ],
        ),
        const SizedBox(height: 5),
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: fill,
            border: Border.all(
              color: isDark
                  ? AppColors.accentGold.withValues(alpha: 0.2)
                  : border,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          alignment: AlignmentDirectional.centerEnd,
          child: Theme(
            data: Theme.of(
              context,
            ).copyWith(canvasColor: surfaceForMenu(context)),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: v,
                isDense: true,
                isExpanded: true,
                menuMaxHeight: 280,
                icon: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 18,
                  color: text2,
                ),
                style: TextStyle(fontSize: 12, color: text1),
                items: options
                    .map(
                      (it) => DropdownMenuItem(
                        value: it,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Text(it),
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (s) {
                  if (s != null) onPick(s);
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  Color surfaceForMenu(BuildContext context) =>
      Theme.of(context).colorScheme.surfaceContainerLowest;
}

// ══════════════════════════════════════════════════════════════════════════════
// RESULTS HEADER
// ══════════════════════════════════════════════════════════════════════════════
class _ResultsHeader extends StatelessWidget {
  final int shownCount;
  final int matchedTotal;
  final int catalogTotal;
  final String sortBy;
  final bool sortAscending;
  final Color surface;
  final Color text1;
  final Color text2;
  final Color border;
  final bool isDark;
  final ValueChanged<String> onSortChanged;
  final VoidCallback onSortDirectionToggle;

  /// يبدأ وضع التحديد والحذف الجماعي.
  final VoidCallback onSelect;

  const _ResultsHeader({
    required this.onSelect,
    required this.shownCount,
    required this.matchedTotal,
    required this.catalogTotal,
    required this.sortBy,
    required this.sortAscending,
    required this.surface,
    required this.text1,
    required this.text2,
    required this.border,
    required this.isDark,
    required this.onSortChanged,
    required this.onSortDirectionToggle,
  });

  static const _sortChoices = ['الاسم', 'السعر', 'الكمية', 'تاريخ الإضافة'];

  @override
  Widget build(BuildContext context) {
    final layout = context.screenLayout;
    final extraCatalog = catalogTotal != matchedTotal && catalogTotal > 0
        ? ' · إجمالي النشط: $catalogTotal'
        : '';
    final sum = 'عرض $shownCount من أصل $matchedTotal منتج$extraCatalog';
    return Container(
      margin: EdgeInsetsDirectional.fromSTEB(
        layout.pageHorizontalGap,
        0,
        layout.pageHorizontalGap,
        0,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? AppColors.accentGold.withValues(alpha: 0.3) : border,
        ),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          final narrow = c.maxWidth < 640;
          final sortControls = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('الفرز', style: TextStyle(fontSize: 11, color: text2)),
              const SizedBox(width: 8),
              Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  border: Border.all(
                    color: isDark
                        ? AppColors.accentGold.withValues(alpha: 0.2)
                        : border,
                  ),
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.06)
                      : const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: AlignmentDirectional.centerEnd,
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: _sortChoices.contains(sortBy) ? sortBy : 'الاسم',
                    isDense: true,
                    icon: Icon(Icons.sort_rounded, size: 16, color: text2),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: text1,
                    ),
                    items: _sortChoices
                        .map(
                          (v) => DropdownMenuItem(
                            value: v,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: Text(v),
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) onSortChanged(v);
                    },
                  ),
                ),
              ),
              IconButton(
                tooltip: sortAscending ? 'تصاعدي' : 'تنازلي',
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  sortAscending
                      ? Icons.arrow_circle_up_rounded
                      : Icons.arrow_circle_down_rounded,
                  color: text1,
                  size: 22,
                ),
                onPressed: onSortDirectionToggle,
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: matchedTotal == 0 ? null : onSelect,
                icon: const Icon(Icons.checklist_rtl_rounded, size: 16),
                label: const Text('تحديد'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.accentGold,
                  side: BorderSide(
                    color: AppColors.accentGold.withValues(alpha: .6),
                  ),
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          );
          if (narrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  sum,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: text1,
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    reverse: true,
                    child: sortControls,
                  ),
                ),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  sum,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: text1,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              sortControls,
            ],
          );
        },
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// SKELETON / EMPTY (شبكة المنتجات)
// ══════════════════════════════════════════════════════════════════════════════
class _ProductCardSkeleton extends StatelessWidget {
  const _ProductCardSkeleton({
    required this.surface,
    required this.border,
    required this.text2,
  });

  final Color surface;
  final Color border;
  final Color text2;

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.accentGold.withValues(alpha: 0.15)),
      ),
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ColoredBox(
                  color: text2.withValues(alpha: 0.08),
                  child: Center(
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: text2.withValues(alpha: 0.12),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: 6,
                    end: 6,
                    top: 8,
                    bottom: 6,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        height: 10,
                        margin: const EdgeInsets.symmetric(horizontal: 8),
                        decoration: BoxDecoration(
                          color: text2.withValues(alpha: 0.2),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        height: 9,
                        margin: const EdgeInsets.symmetric(horizontal: 20),
                        decoration: BoxDecoration(
                          color: text2.withValues(alpha: 0.16),
                        ),
                      ),
                      const Spacer(),
                      Container(
                        height: 8,
                        margin: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: text2.withValues(alpha: 0.14),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          PositionedDirectional(
            top: 4,
            start: 4,
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: text2.withValues(alpha: 0.1),
                border: Border.all(color: border.withValues(alpha: 0.35)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProductsEmptyBlock extends StatelessWidget {
  const _ProductsEmptyBlock({
    required this.isDark,
    required this.catalogTotal,
    required this.matchedTotal,
    required this.onClearFilters,
    required this.onAddFirst,
  });

  final bool isDark;
  final int catalogTotal;
  final int matchedTotal;
  final VoidCallback onClearFilters;
  final VoidCallback onAddFirst;

  @override
  Widget build(BuildContext context) {
    final txt = Theme.of(context).colorScheme.onSurfaceVariant;
    final title = catalogTotal == 0
        ? 'لا توجد منتجات بعد'
        : 'لا توجد منتجات تطابق بحثك';
    final sub = catalogTotal == 0
        ? 'ابدأ بإضافة أول صنف إلى المخزون.'
        : 'جرّب تغيير كلمات البحث أو إلغاء الفلتر.';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                color: _kNavy.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.inventory_2_outlined,
                size: 36,
                color: _kNavy,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : _kText1,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              sub,
              style: TextStyle(color: isDark ? Colors.white54 : txt),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 22),
            if (catalogTotal == 0)
              ElevatedButton.icon(
                onPressed: onAddFirst,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('+ إضافة أول منتج'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kGreen,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.zero,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                ),
              )
            else ...[
              if (catalogTotal > 0 && matchedTotal == 0)
                OutlinedButton(
                  onPressed: onClearFilters,
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: borderColor(context)),
                  ),
                  child: const Text('إلغاء الفلتر'),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Color borderColor(BuildContext context) =>
      Theme.of(context).colorScheme.outline.withValues(alpha: 0.5);
}

List<PopupMenuEntry<String>> _productPopupMenuEntries({
  required bool isPinned,
  required bool active,
  required bool hasTogglePin,
}) {
  return [
    if (hasTogglePin) ...[
      PopupMenuItem(
        value: isPinned ? 'unpin' : 'pin',
        child: Text(
          isPinned ? 'إلغاء التثبيت من الرئيسية' : 'تثبيت في الرئيسية',
        ),
      ),
      const PopupMenuDivider(),
    ],
    const PopupMenuItem(value: 'edit', child: Text('تعديل')),
    const PopupMenuItem(value: 'print_bc', child: Text('طباعة باركود')),
    PopupMenuItem(
      value: 'toggle_active',
      child: Text(active ? 'تعطيل' : 'تفعيل'),
    ),
    const PopupMenuDivider(),
    const PopupMenuItem(
      value: 'delete',
      child: Text('حذف', style: TextStyle(color: Colors.red)),
    ),
  ];
}

/// نفس منطق عرض الكمية في بطاقات المنتجات المثبّتة بالرئيسية (`wide_home_product_rail`).
String _inventoryProductStockLine(Map<String, dynamic> p) {
  final track = ((p['trackInventory'] as num?)?.toInt() ?? 1) != 0;
  if (!track) return 'غير متتبّع';
  final q = p['qty'];
  if (q == null) return '—';
  final n = (q as num).toDouble();
  if (n < 0) return '—';
  if (n.abs() < 1e-9) return '0';
  if ((n % 1).abs() < 1e-6) {
    return IraqiCurrencyFormat.formatInt(n);
  }
  return IraqiCurrencyFormat.formatDecimal2(n);
}

/// صورة المنتج (ملف محلي أو رابط شبكة) — يطابق منطق `dashboard_view` [_heroThumb].
class _InventoryProductThumb extends StatelessWidget {
  const _InventoryProductThumb({
    required this.product,
    required this.border,
    required this.isDark,
    required this.iconMuted,
  });

  final Map<String, dynamic> product;
  final Color border;
  final bool isDark;
  final Color iconMuted;

  static const BorderRadius _topRadius = BorderRadius.vertical(
    top: Radius.circular(12),
  );

  Widget _placeholder() {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : const Color(0xFFF1F5F9),
        borderRadius: _topRadius,
        border: Border.all(color: border),
      ),
      child: Center(
        child: Icon(Icons.inventory_2_outlined, size: 34, color: iconMuted),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final path = (product['imagePath'] as String?)?.trim();
    final urlRaw = (product['imageUrl'] as String?)?.trim();
    final media = (path != null && path.isNotEmpty)
        ? path
        : (urlRaw != null && urlRaw.isNotEmpty ? urlRaw : null);
    if (media != null) {
      return ClipRRect(
        borderRadius: _topRadius,
        child: ProductMediaImage(
          pathOrUrl: media,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          placeholder: _placeholder(),
          errorBuilder: (_, __, ___) => _placeholder(),
        ),
      );
    }

    return _placeholder();
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// PRODUCT CARD (شبكة)
// ══════════════════════════════════════════════════════════════════════════════
class _ProductCard extends StatefulWidget {
  final Map<String, dynamic> product;
  final _CardSelect select;
  final Color surface;
  final Color text1;
  final Color text2;
  final Color border;
  final bool isDark;

  const _ProductCard({
    required this.product,
    required this.select,
    required this.surface,
    required this.text1,
    required this.text2,
    required this.border,
    required this.isDark,
  });

  @override
  State<_ProductCard> createState() => _ProductCardState();
}

class _ProductCardState extends State<_ProductCard> {
  bool _hover = false;
  Offset? _lastPointer;
  final ProductRepository _repo = ProductRepository();
  int? _variantSumQty;
  bool _variantSumLoading = false;

  /// و5: «17 كرتون و17 قطعة» للصنف الذي له وحدة كبرى.
  String? _unitsText;

  @override
  void initState() {
    super.initState();
    _maybeLoadVariantSum();
    _loadUnitsText();
  }

  Future<void> _loadUnitsText() async {
    final p = widget.product;
    final pid = (p['id'] as num?)?.toInt();
    if (pid == null) return;
    try {
      final all = await ProductUnits.allBigUnits(
        await DatabaseHelper().database,
      );
      final units = all[pid];
      if (!mounted || units == null || units.isEmpty) {
        if (mounted && _unitsText != null) setState(() => _unitsText = null);
        return;
      }
      final qty = (p['qty'] as num?)?.toDouble() ?? 0;
      if (qty.abs() < 1e-9) return;
      final t = ProductUnits.breakdown(
        qty,
        units: units,
        base: ProductUnits.baseName(
          ((p['stockBaseKind'] as num?) ?? 0).toInt(),
        ),
      );
      if (mounted) setState(() => _unitsText = t);
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant _ProductCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.product['id'] != widget.product['id'] ||
        oldWidget.product['qty'] != widget.product['qty']) {
      _variantSumQty = null;
      _variantSumLoading = false;
      _maybeLoadVariantSum();
      _unitsText = null;
      _loadUnitsText();
    }
  }

  void _maybeLoadVariantSum() {
    final p = widget.product;
    final pid = (p['id'] as num?)?.toInt() ?? 0;
    if (pid <= 0) return;
    final track = ((p['trackInventory'] as num?)?.toInt() ?? 1) != 0;
    if (!track) return;
    final rawQty = (p['qty'] as num?)?.toDouble() ?? 0;
    if (rawQty > 0) return;
    if (_variantSumLoading || _variantSumQty != null) return;
    _variantSumLoading = true;
    Future(() async {
      try {
        final vars = await ProductVariantsRepository.instance
            .getVariantsForProduct(pid);
        final sum = vars.fold<int>(
          0,
          (s, r) => s + ((r['quantity'] as num?)?.toInt() ?? 0),
        );
        if (!mounted) return;
        setState(() => _variantSumQty = sum);
      } catch (_) {
        if (!mounted) return;
        setState(() => _variantSumQty = null);
      } finally {
        _variantSumLoading = false;
      }
    });
  }

  Future<void> _applyProductMenuChoice(String? choice) async {
    final p = widget.product;
    final pid = (p['id'] as num?)?.toInt();
    if (choice == null || pid == null) return;
    final pinned = (p['isPinned'] as num?)?.toInt() == 1;
    final active = ((p['isActive'] as num?)?.toInt() ?? 1) != 0;

    if (choice == 'pin' || choice == 'unpin') {
      await _repo.setProductPinned(pid, !pinned);
      if (!mounted) return;
      await context.read<InventoryProductsProvider>().refresh();
    } else if (choice == 'edit') {
      final saved = await Navigator.push<bool>(
        context,
        MaterialPageRoute<bool>(
          builder: (_) => ProductEditScreen(productId: pid),
        ),
      );
      if (saved == true && mounted) {
        await context.read<InventoryProductsProvider>().refresh();
      }
    } else if (choice == 'print_bc') {
      await Navigator.push<void>(
        context,
        MaterialPageRoute<void>(
          builder: (_) => BarcodeLabelsScreen(focusProductIds: [pid]),
        ),
      );
    } else if (choice == 'toggle_active') {
      if (active) {
        await _repo.deactivateProduct(pid);
      } else {
        await _repo.activateProduct(pid);
      }
      if (!mounted) return;
      await context.read<InventoryProductsProvider>().refresh();
    } else if (choice == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('حذف المنتج'),
          content: const Text(
            'سيتم إخفاء المنتج من القوائم (حذف منطقي) بدون كسر الفواتير المرتبطة.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade700,
              ),
              child: const Text('حذف'),
            ),
          ],
        ),
      );
      if (ok == true && mounted) {
        await _repo.deactivateProduct(pid);
        await context.read<InventoryProductsProvider>().refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    final id = (p['id'] as num?)?.toInt();
    final active = ((p['isActive'] as num?)?.toInt() ?? 1) != 0;
    final pinned = (p['isPinned'] as num?)?.toInt() == 1;
    final isService = ((p['isService'] as num?)?.toInt() ?? 0) == 1;
    final track = ((p['trackInventory'] as num?)?.toInt() ?? 1) != 0;
    final rawQty = ((p['qty'] as num?)?.toDouble() ?? 0);
    final storeQty = ((p['storeQty'] as num?)?.toDouble() ?? 0);
    final needsVariantFix = track && id != null && rawQty <= 0;
    final variantSum = (id == null) ? null : _variantSumQty;
    final effectiveQty = needsVariantFix && variantSum != null
        ? variantSum.toDouble()
        : rawQty;
    final stock = needsVariantFix && variantSum != null
        ? IraqiCurrencyFormat.formatInt(effectiveQty)
        : _inventoryProductStockLine(p);
    final outOfStock = track && effectiveQty <= 0;

    final sellN = (p['sell'] as num?)?.toDouble() ?? 0;
    final name = (p['name'] as String?)?.trim().isNotEmpty == true
        ? '${p['name']}'.trim()
        : 'منتج';
    final priceLabel = IraqiCurrencyFormat.formatIqd(sellN);

    final border2 = widget.isDark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.black.withValues(alpha: 0.10);
    final textMuted = widget.isDark ? Colors.white60 : const Color(0xFF64748B);
    final stockColor = !track
        ? textMuted
        : effectiveQty <= 0
        ? const Color(0xFFEF4444)
        : (effectiveQty < 5 ? const Color(0xFFF59E0B) : textMuted);
    const priceTeal = Color(0xFF0D9488);

    final cardFill = widget.isDark
        ? Colors.white.withValues(alpha: outOfStock ? 0.02 : 0.04)
        : (outOfStock ? Colors.white.withValues(alpha: 0.55) : Colors.white);

    final selected =
        widget.select.active && id != null && widget.select.isSelected(id);

    Future<void> openActionMenu(Offset global) async {
      if (id == null) return;
      final overlay =
          Overlay.of(context).context.findRenderObject()! as RenderBox;
      final pos = RelativeRect.fromRect(
        Rect.fromLTWH(global.dx, global.dy, 1, 1),
        Offset.zero & overlay.size,
      );
      final choice = await showMenu<String>(
        context: context,
        position: pos,
        items: _productPopupMenuEntries(
          isPinned: pinned,
          active: active,
          hasTogglePin: true,
        ),
      );
      if (!context.mounted) return;
      await _applyProductMenuChoice(choice);
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        color: Colors.transparent,
        child: Listener(
          onPointerDown: (e) => _lastPointer = e.position,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              if (id == null) return;
              if (widget.select.active) {
                widget.select.onToggle(
                  id,
                  range: HardwareKeyboard.instance.isShiftPressed,
                );
                return;
              }
              openThenRefreshOnChange(
                context,
                MaterialPageRoute<bool>(
                  builder: (_) => ProductEditScreen(productId: id),
                ),
                () => context.read<InventoryProductsProvider>().refresh(),
              );
            },
            onSecondaryTap: id == null
                ? null
                : () {
                    final ox = _lastPointer;
                    if (ox == null) return;
                    openActionMenu(ox);
                  },
            onLongPress: id == null
                ? null
                : () {
                    // الضغط المطوّل يبدأ التحديد بهذا المنتج؛ قائمة الإجراءات
                    // على الزر الأيمن وزر «⋯».
                    if (widget.select.active) {
                      widget.select.onToggle(id, range: false);
                    } else {
                      widget.select.onStart(id);
                    }
                  },
            mouseCursor: SystemMouseCursors.click,
            hoverColor: widget.isDark
                ? Colors.white10
                : Colors.black.withValues(alpha: .04),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: selected
                    ? AppColors.accentGold.withValues(
                        alpha: widget.isDark ? 0.16 : 0.08,
                      )
                    : _hover
                    ? (widget.isDark
                          ? cardFill.withValues(alpha: 0.08)
                          : (outOfStock
                                ? const Color(0xFFF8FAFC)
                                : const Color(0xFFF8FAFF)))
                    : cardFill,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  width: selected ? 2 : 1,
                  color: selected || _hover
                      ? AppColors.accentGold
                      : widget.isDark
                      ? AppColors.accentGold.withValues(alpha: 0.15)
                      : widget.border,
                ),
                boxShadow: widget.isDark
                    ? (_hover
                          ? [
                              BoxShadow(
                                color: AppGlass.goldGlow,
                                blurRadius: 16,
                              ),
                            ]
                          : null)
                    : [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: _hover ? 0.08 : 0.04,
                          ),
                          blurRadius: _hover ? 12 : 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: _InventoryProductThumb(
                          product: p,
                          border: border2,
                          isDark: widget.isDark,
                          iconMuted: widget.text2.withValues(alpha: 0.55),
                        ),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(
                            start: 6,
                            end: 6,
                            top: 6,
                            bottom: 6,
                          ),
                          child: LayoutBuilder(
                            builder: (context, box) {
                              final tight = box.maxHeight < 72;
                              final nameStyle = TextStyle(
                                fontSize: tight ? 10.5 : 11,
                                fontWeight: FontWeight.w800,
                                color: widget.text1,
                                height: 1.05,
                              );
                              final priceStyle = TextStyle(
                                fontSize: tight ? 10.0 : 10.5,
                                fontWeight: FontWeight.w800,
                                color: widget.isDark
                                    ? Colors.white70
                                    : priceTeal,
                              );
                              final stockStyle = TextStyle(
                                fontSize: tight ? 9.5 : 9.5,
                                fontWeight: FontWeight.w700,
                                color: stockColor,
                              );
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: nameStyle,
                                  ),
                                  SizedBox(height: tight ? 2 : 3),
                                  Text(
                                    priceLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: priceStyle,
                                  ),
                                  Expanded(
                                    child: Align(
                                      alignment: Alignment.bottomCenter,
                                      child: isService
                                          ? Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 3,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: widget.isDark
                                                    ? const Color(
                                                        0xFF0F172A,
                                                      ).withValues(alpha: 0.55)
                                                    : const Color(
                                                        0xFF2563EB,
                                                      ).withValues(alpha: 0.10),
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                                border: Border.all(
                                                  color: widget.isDark
                                                      ? Colors.white.withValues(
                                                          alpha: 0.12,
                                                        )
                                                      : const Color(
                                                          0xFF2563EB,
                                                        ).withValues(
                                                          alpha: 0.22,
                                                        ),
                                                ),
                                              ),
                                              child: Text(
                                                'خدمة فنية',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  fontSize: 9.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: widget.isDark
                                                      ? Colors.white70
                                                      : const Color(0xFF1D4ED8),
                                                ),
                                              ),
                                            )
                                          : Text(
                                              storeQty > 1e-9
                                                  ? 'الكمية المتاحة: ${_unitsText ?? stock}\n(منها في المخزن ${StockQtyFormat.format(storeQty)})'
                                                  : 'الكمية المتاحة: ${_unitsText ?? stock}',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              textAlign: TextAlign.center,
                                              style: stockStyle,
                                            ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (widget.select.active && id != null)
                    PositionedDirectional(
                      top: 6,
                      start: 6,
                      child: ProductSelectCheck(selected: selected),
                    )
                  else
                    PositionedDirectional(
                      top: 4,
                      start: 4,
                      child: _OptionsBtn(
                        isDark: widget.isDark,
                        border: widget.border,
                        isPinned: pinned,
                        isActive: active,
                        hasTogglePin: id != null,
                        onMenuChoice: (v) =>
                            unawaited(_applyProductMenuChoice(v)),
                      ),
                    ),
                  if (outOfStock)
                    PositionedDirectional(
                      top: 6,
                      end: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'نفذ',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OptionsBtn extends StatelessWidget {
  final bool isDark;
  final Color border;
  final bool isPinned;
  final bool isActive;
  final bool hasTogglePin;
  final void Function(String value) onMenuChoice;

  const _OptionsBtn({
    required this.isDark,
    required this.border,
    required this.isPinned,
    required this.isActive,
    required this.hasTogglePin,
    required this.onMenuChoice,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        border: Border.all(
          color: isDark ? AppColors.accentGold.withValues(alpha: 0.2) : border,
        ),
        borderRadius: BorderRadius.circular(8),
        color: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : const Color(0xFFF8FAFC),
      ),
      child: PopupMenuButton<String>(
        padding: EdgeInsets.zero,
        tooltip: 'خيارات المنتج',
        icon: Icon(
          Icons.more_horiz_rounded,
          size: 18,
          color: isDark ? Colors.white54 : _kText2,
        ),
        onSelected: (v) => onMenuChoice(v),
        itemBuilder: (_) => _productPopupMenuEntries(
          isPinned: isPinned,
          active: isActive,
          hasTogglePin: hasTogglePin,
        ),
      ),
    );
  }
}
