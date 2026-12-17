import 'dart:async' show Timer, unawaited;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../guides/guide_anchor.dart';
import '../../models/print_settings_data.dart';
import '../../printing/barcode_label.dart';
import '../../printing/barcode_label_printer.dart';
import '../../printing/car_sticker.dart' show LabelPrinterConnection;
import '../../printing/printing_center_screen.dart';
import '../../printing/receipt_model.dart' show ReceiptTemplates;
import '../../providers/global_barcode_route_bridge.dart';
import '../../providers/print_settings_provider.dart';
import '../../services/barcode_label_repository.dart';
import '../../services/effective_store_branding.dart';
import '../../services/tenant_context_service.dart';

/// طباعة ملصقات الباركود: قائمة جاهزة بالمنتجات التي تحتاج ملصقاً، تختار
/// منها بمربعات، وعدد كل منتج يبدأ بكميته في المخزون، ثم تطبع مباشرة على
/// طابعة الملصقات. بعد نجاح الطباعة فقط يُثبَّت الرمز ويُسجَّل السعر.
class BarcodeLabelsScreen extends StatefulWidget {
  const BarcodeLabelsScreen({super.key, this.focusProductIds, this.repository});

  /// تُختار هذه المنتجات عند الفتح (بعد حفظ منتج بلا باركود).
  final List<int>? focusProductIds;

  /// للاختبارات.
  final BarcodeLabelRepository? repository;

  @override
  State<BarcodeLabelsScreen> createState() => _BarcodeLabelsScreenState();
}

class _BarcodeLabelsScreenState extends State<BarcodeLabelsScreen> {
  late final BarcodeLabelRepository _repo =
      widget.repository ??
      BarcodeLabelRepository(
        tenantId: TenantContextService.instance.activeTenantId,
      );

  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _searchDebounce;
  GlobalBarcodeRouteBridge? _bridge;

  LabelTab _tab = LabelTab.missing;
  List<LabelProduct> _items = const [];
  Map<LabelTab, int> _counts = const {};
  bool _loading = true;

  /// المختارة: رقم المنتج ← عدد الملصقات. تبقى عند تغيير التبويب.
  final Map<int, int> _copies = {};
  final Map<int, LabelProduct> _known = {};

  BarcodeLabelPaper _paper = const BarcodeLabelPaper();
  LabelPrinterConnection _conn = const LabelPrinterConnection();
  PrintSettingsData? _branded;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        _bridge = context.read<GlobalBarcodeRouteBridge>();
        _bridge!.setBarcodePriorityHandler(this, _onScan);
      } catch (_) {}
      await _loadSetup();
      await _reload(first: true);
    });
  }

  @override
  void dispose() {
    _bridge?.clearBarcodePriorityHandler(this);
    _searchDebounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _loadSetup() async {
    final paper = await BarcodeLabelPaper.load();
    final conn = await LabelPrinterConnection.load();
    PrintSettingsData? branded;
    try {
      final prov = context.read<PrintSettingsProvider>();
      if (!prov.isReady) await prov.load();
      if (!mounted) return;
      branded = await EffectiveStoreBranding.resolveFromContext(
        context,
        base: prov.data,
      );
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _paper = paper;
      _conn = conn;
      _branded = branded;
    });
  }

  BarcodeLabelDesign get _design {
    try {
      final d = context.read<PrintSettingsProvider>().data;
      return ReceiptTemplates(d.receiptTemplates).barcodeLabelDesign;
    } catch (_) {
      return const BarcodeLabelDesign();
    }
  }

  Future<void> _reload({bool first = false}) async {
    setState(() => _loading = true);
    final counts = await _repo.counts();
    var tab = _tab;
    final focus = widget.focusProductIds?.where((e) => e > 0).toSet() ?? {};
    if (first && focus.isNotEmpty) tab = LabelTab.all;
    if (first && focus.isEmpty && (counts[LabelTab.missing] ?? 0) == 0) {
      tab = (counts[LabelTab.priceChanged] ?? 0) > 0
          ? LabelTab.priceChanged
          : LabelTab.all;
    }
    final items = await _repo.list(tab, query: _search.text);
    if (!mounted) return;
    setState(() {
      _tab = tab;
      _counts = counts;
      _items = items;
      for (final p in items) {
        _known[p.id] = p;
      }
      if (first) {
        for (final p in items) {
          if (focus.contains(p.id)) _copies[p.id] = p.suggestedCopies;
        }
      }
      _loading = false;
    });
  }

  void _setTab(LabelTab t) {
    if (t == _tab) return;
    _tab = t;
    unawaited(_reload());
  }

  void _onSearch(String _) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(_reload()),
    );
  }

  Future<bool> _onScan(String raw) async {
    final p = await _repo.byBarcode(raw);
    if (!mounted) return true;
    final messenger = ScaffoldMessenger.of(context);
    if (p == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('لا يوجد منتج بهذا الباركود')),
      );
      return true;
    }
    setState(() {
      _known[p.id] = p;
      _copies[p.id] = (_copies[p.id] ?? 0) + 1;
    });
    messenger.showSnackBar(
      SnackBar(content: Text('أُضيف «${p.name}» (${_copies[p.id]})')),
    );
    return true;
  }

  // ------------------------------------------------------------ الاختيار

  bool get _allSelected =>
      _items.isNotEmpty && _items.every((p) => _copies.containsKey(p.id));

  void _toggleAll(bool on) => setState(() {
    for (final p in _items) {
      if (on) {
        _copies.putIfAbsent(p.id, () => p.suggestedCopies);
      } else {
        _copies.remove(p.id);
      }
    }
  });

  void _toggle(LabelProduct p, bool on) => setState(() {
    on ? _copies[p.id] = p.suggestedCopies : _copies.remove(p.id);
  });

  void _setCopies(LabelProduct p, int n) =>
      setState(() => _copies[p.id] = n.clamp(1, 999));

  int get _totalLabels => _copies.values.fold(0, (a, b) => a + b);

  List<LabelProduct> get _selected => [
    for (final e in _copies.entries)
      if (_known[e.key] != null) _known[e.key]!,
  ];

  // ------------------------------------------------------------ الطباعة

  BarcodeLabelData _data(LabelProduct p) => BarcodeLabelData(
    name: p.name,
    barcode: p.barcode,
    spec: p.spec,
    price: p.price,
    byWeight: p.byWeight,
    storeName: _branded?.storeTitleLine.trim() ?? '',
    logoBytes: _branded?.storeLogoBytes,
  );

  Future<void> _openSetup() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const PrintingCenterScreen(barcodeOnly: true),
      ),
    );
    if (mounted) await _loadSetup();
  }

  Future<void> _print() async {
    final picked = _selected;
    if (picked.isEmpty) return;
    if (!_conn.isConfigured) {
      await _openSetup();
      return;
    }
    final coded = await _repo.withCodes(picked);
    if (!mounted) return;
    final design = _design;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => _ConfirmDialog(
        products: coded.length,
        labels: _totalLabels,
        paper: _paper,
        first: _data(coded.first),
        design: design,
      ),
    );
    if (ok != true || !mounted) return;
    final jobs = [
      for (final p in coded) BarcodeLabelJob(_data(p), _copies[p.id] ?? 1),
    ];
    final progress = ValueNotifier<double>(0);
    var cancel = false;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => _ProgressDialog(
          progress: progress,
          labels: _totalLabels,
          onCancel: () => cancel = true,
        ),
      ),
    );
    final r = await BarcodeLabelPrinter.print(
      jobs,
      design,
      _paper,
      _conn,
      onProgress: (n, total) => progress.value = n / total,
      cancelled: () => cancel,
    );
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    final messenger = ScaffoldMessenger.of(context);
    if (!r.ok) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '${r.message ?? 'تعذرت الطباعة.'} لم يُحفظ شيء، والمنتجات باقية في القائمة.',
          ),
        ),
      );
      return;
    }
    await _repo.markPrinted(coded);
    if (!mounted) return;
    setState(_copies.clear);
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          'أُرسل ${jobs.fold(0, (a, j) => a + j.copies)} ملصقاً لـ ${coded.length} منتج.',
        ),
      ),
    );
    await _reload();
  }

  // ------------------------------------------------------------ الواجهة

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyP, control: true): () =>
              unawaited(_print()),
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
              _searchFocus.requestFocus(),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              title: const Text('طباعة ملصقات باركود'),
              actions: [
                IconButton(
                  key: const ValueKey('labels-setup'),
                  tooltip: 'ضبط الطابعة والمقاس والتصميم',
                  onPressed: _openSetup,
                  icon: const Icon(Icons.tune),
                ),
              ],
            ),
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: SegmentedButton<LabelTab>(
                        key: const ValueKey('labels-tabs'),
                        segments: [
                          for (final t in LabelTab.values)
                            ButtonSegment(
                              value: t,
                              label: Text(
                                '${t.label} (${_counts[t] ?? 0})',
                                key: ValueKey('labels-tab-${t.name}'),
                              ),
                            ),
                        ],
                        selected: {_tab},
                        showSelectedIcon: false,
                        onSelectionChanged: (s) => _setTab(s.first),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                      child: TextField(
                        key: const ValueKey('labels-search'),
                        controller: _search,
                        focusNode: _searchFocus,
                        onChanged: _onSearch,
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: const Icon(Icons.search),
                          hintText: 'ابحث بالاسم أو الرمز، أو امسح الباركود',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    if (_items.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: CheckboxListTile(
                          key: const ValueKey('labels-select-all'),
                          controlAffinity: ListTileControlAffinity.leading,
                          dense: true,
                          value: _allSelected,
                          onChanged: (v) => _toggleAll(v ?? false),
                          title: Text('تحديد الكل (${_items.length})'),
                        ),
                      ),
                    Expanded(
                      child: _loading
                          ? const Center(child: CircularProgressIndicator())
                          : _items.isEmpty
                          ? _Empty(tab: _tab)
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                              itemCount: _items.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 6),
                              itemBuilder: (_, i) {
                                final p = _items[i];
                                return _Row(
                                  key: ValueKey('labels-row-${p.id}'),
                                  product: p,
                                  copies: _copies[p.id],
                                  onToggle: (on) => _toggle(p, on),
                                  onCopies: (n) => _setCopies(p, n),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            ),
            bottomNavigationBar: _BottomBar(
              products: _copies.length,
              labels: _totalLabels,
              paper: _paper,
              ready: _conn.isConfigured,
              onPrint: _copies.isEmpty ? null : () => unawaited(_print()),
              onSetup: _openSetup,
              color: cs.surfaceContainer,
            ),
          ),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.tab});

  final LabelTab tab;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = switch (tab) {
      LabelTab.missing => 'كل المنتجات لها باركود أو طُبع لها ملصق.',
      LabelTab.priceChanged => 'لا منتج تغيّر سعره بعد آخر طباعة.',
      LabelTab.all => 'لا توجد منتجات بهذا البحث.',
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_outline, size: 48, color: cs.primary),
            const SizedBox(height: 10),
            Text(text, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.product,
    required this.copies,
    required this.onToggle,
    required this.onCopies,
    super.key,
  });

  final LabelProduct product;
  final int? copies;
  final ValueChanged<bool> onToggle;
  final ValueChanged<int> onCopies;

  static String money(double v) {
    final s = v.round().abs().toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }

  static String qtyText(double q) =>
      q == q.roundToDouble() ? '${q.toInt()}' : q.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final p = product;
    final on = copies != null;
    final light = Theme.of(context).brightness == Brightness.light;
    final sub = <String>[
      if (p.spec.isNotEmpty) p.spec,
      if (p.tracked) 'المخزون ${qtyText(p.qty)}',
      p.internal
          ? (p.barcode.isEmpty ? 'بلا رمز' : 'رمز داخلي')
          : 'باركود المصنع',
    ];
    return Material(
      color: !on
          ? cs.surfaceContainerLow
          : light
          ? cs.primary.withValues(alpha: 0.08)
          : cs.primaryContainer.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: on && light
            ? BorderSide(color: cs.primary.withValues(alpha: 0.6), width: 1.2)
            : BorderSide.none,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => onToggle(!on),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
          child: Row(
            children: [
              Checkbox(value: on, onChanged: (v) => onToggle(v ?? false)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      sub.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 2),
                    Text.rich(
                      TextSpan(
                        children: [
                          if (p.priceChanged) ...[
                            TextSpan(
                              text: money(p.printedPrice!),
                              style: TextStyle(
                                decoration: TextDecoration.lineThrough,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const TextSpan(text: '  ←  '),
                          ],
                          TextSpan(
                            text:
                                '${money(p.price)} د.ع${p.byWeight ? '/كغم' : ''}',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                      style: t.bodyMedium,
                    ),
                  ],
                ),
              ),
              if (on) _Stepper(value: copies!, onChanged: onCopies),
            ],
          ),
        ),
      ),
    );
  }
}

class _Stepper extends StatefulWidget {
  const _Stepper({required this.value, required this.onChanged});

  final int value;
  final ValueChanged<int> onChanged;

  @override
  State<_Stepper> createState() => _StepperState();
}

class _StepperState extends State<_Stepper> {
  late final _ctrl = TextEditingController(text: '${widget.value}');

  @override
  void didUpdateWidget(_Stepper old) {
    super.didUpdateWidget(old);
    if (_ctrl.text != '${widget.value}') _ctrl.text = '${widget.value}';
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'أقل',
          visualDensity: VisualDensity.compact,
          onPressed: widget.value > 1
              ? () => widget.onChanged(widget.value - 1)
              : null,
          icon: const Icon(Icons.remove_circle_outline),
        ),
        SizedBox(
          width: 52,
          child: TextField(
            controller: _ctrl,
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(3),
            ],
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(vertical: 8),
            ),
            onChanged: (v) {
              final n = int.tryParse(v);
              if (n != null && n > 0) widget.onChanged(n);
            },
          ),
        ),
        IconButton(
          tooltip: 'أكثر',
          visualDensity: VisualDensity.compact,
          onPressed: widget.value < 999
              ? () => widget.onChanged(widget.value + 1)
              : null,
          icon: const Icon(Icons.add_circle_outline),
        ),
      ],
    );
  }
}

class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.products,
    required this.labels,
    required this.paper,
    required this.ready,
    required this.onPrint,
    required this.onSetup,
    required this.color,
  });

  final int products;
  final int labels;
  final BarcodeLabelPaper paper;
  final bool ready;
  final VoidCallback? onPrint;
  final VoidCallback onSetup;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: color,
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$products منتج · $labels ملصق',
                          key: const ValueKey('labels-total'),
                          style: t.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        InkWell(
                          onTap: onSetup,
                          child: Text(
                            ready
                                ? 'ورق ${paper.label}'
                                      '${paper.perRow > 1 ? ' · ${paper.perRow} في الصف' : ''}'
                                : 'لم تُضبط طابعة الملصقات على هذا الجهاز',
                            style: t.bodySmall?.copyWith(
                              color: ready ? cs.onSurfaceVariant : cs.error,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  GuideAnchor(
                    id: OilGuideAnchors.barcodeLabelsPrint,
                    child: FilledButton.icon(
                      key: const ValueKey('labels-print'),
                      onPressed: onPrint,
                      icon: Icon(ready ? Icons.print_rounded : Icons.tune),
                      label: Text(ready ? 'اطبع' : 'اضبط الطابعة'),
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

class _ConfirmDialog extends StatefulWidget {
  const _ConfirmDialog({
    required this.products,
    required this.labels,
    required this.paper,
    required this.first,
    required this.design,
  });

  final int products;
  final int labels;
  final BarcodeLabelPaper paper;
  final BarcodeLabelData first;
  final BarcodeLabelDesign design;

  @override
  State<_ConfirmDialog> createState() => _ConfirmDialogState();
}

class _ConfirmDialogState extends State<_ConfirmDialog> {
  ui.Image? _img;

  @override
  void initState() {
    super.initState();
    BarcodeLabelRenderer.render(
      widget.first,
      widget.design.onPaper(widget.paper),
      scale: 3,
    ).then((r) {
      if (!mounted) return r.dispose();
      setState(() => _img = r.image);
    });
  }

  @override
  void dispose() {
    _img?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.paper;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text('طباعة ${widget.labels} ملصق'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${widget.products} منتج، على ورق ${p.label}.'),
            const SizedBox(height: 12),
            AspectRatio(
              aspectRatio: p.widthMm / p.heightMm,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: Colors.black26),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: _img == null
                    ? const Center(child: CircularProgressIndicator())
                    : RawImage(image: _img, fit: BoxFit.contain),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'هذا أول ملصق. بعد نجاح الطباعة يُحفظ الرمز الجديد لكل منتج.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const ValueKey('labels-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('اطبع'),
          ),
        ],
      ),
    );
  }
}

class _ProgressDialog extends StatelessWidget {
  const _ProgressDialog({
    required this.progress,
    required this.labels,
    required this.onCancel,
  });

  final ValueNotifier<double> progress;
  final int labels;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text('جارٍ طباعة $labels ملصق'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, v, _) =>
              LinearProgressIndicator(value: v == 0 ? null : v),
        ),
        actions: [
          TextButton(
            key: const ValueKey('labels-stop'),
            onPressed: onCancel,
            child: const Text('إيقاف'),
          ),
        ],
      ),
    );
  }
}
