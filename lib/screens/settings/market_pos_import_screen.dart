import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../services/app_settings_repository.dart';
import '../../services/business_setup_settings.dart';
import '../../services/market_pos_import_service.dart';

class MarketPosImportScreen extends StatefulWidget {
  const MarketPosImportScreen({super.key});

  @override
  State<MarketPosImportScreen> createState() => _MarketPosImportScreenState();
}

class _MarketPosImportScreenState extends State<MarketPosImportScreen> {
  bool _busy = false;
  int _done = 0;
  int _total = 0;
  String? _error;
  MarketPosImportResult? _last;
  /// قاعدة المواد المضمّنة (بيبسي، شيبس…) للسوبرماركت فقط. مخفية حتى يُعرف
  /// التخصص، وتبقى مخفية إن فشلت قراءته.
  bool _showBundledImport = false;

  @override
  void initState() {
    super.initState();
    _loadBusinessVerticalGate();
  }

  Future<void> _loadBusinessVerticalGate() async {
    try {
      final setup = await BusinessSetupSettingsData.load(
        AppSettingsRepository.instance,
      );
      if (!mounted) return;
      setState(() {
        _showBundledImport =
            setup.businessVertical == BusinessVertical.supermarket;
      });
    } catch (_) {
      // فشل قراءة التخصص: تبقى القاعدة المضمّنة مخفية.
    }
  }

  void _onProgress(int done, int total) {
    if (!mounted) return;
    // تحديث كل 25 سطراً يكفي ولا يثقل الشاشة.
    if (done != total && done % 25 != 0) return;
    setState(() {
      _done = done;
      _total = total;
    });
  }

  Future<void> _run(
    Future<MarketPosImportResult> Function() job,
    String okMessage,
  ) async {
    setState(() {
      _busy = true;
      _error = null;
      _last = null;
      _done = 0;
      _total = 0;
    });
    try {
      final r = await job();
      if (!mounted) return;
      setState(() => _last = r);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(okMessage),
          duration: const Duration(milliseconds: 1400),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _humanError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickAndImport() async {
    final picked = await FilePicker.pickFile(type: FileType.any);
    if (picked == null) return;
    Uint8List bytes;
    try {
      bytes = await picked.readAsBytes();
    } catch (_) {
      bytes = Uint8List(0);
    }
    if (!mounted) return;
    if (bytes.isEmpty) {
      setState(() => _error = 'تعذر قراءة الملف المختار.');
      return;
    }
    await _run(
      () => MarketPosImportService.instance.importFromBytes(
        bytes,
        onProgress: _onProgress,
      ),
      'تم الاستيراد',
    );
  }

  Future<void> _runBundledImport() => _run(
        () => MarketPosImportService.instance.importFromBundledAsset(
          onProgress: _onProgress,
        ),
        'تم استيراد المواد المضمّنة',
      );

  String _humanError(Object e) {
    final s = e.toString();
    if (s.contains('not_sqlite')) {
      return 'الملف ليس قاعدة بيانات Market POS (.db). إذا كان داخل RAR أو ZIP فُكّ ضغطه أولاً واختر ملف .db.';
    }
    if (s.contains('no_products_table') ||
        s.contains('no such table: products')) {
      return 'الملف لا يحتوي جدول المنتجات (products). اختر ملف قاعدة Market POS صحيح.';
    }
    if (s.contains('no_name_column')) {
      return 'جدول المنتجات في الملف بلا عمود الاسم (name).';
    }
    if (s.contains('DatabaseException')) {
      return 'تعذر قراءة الملف. تأكد أنه قاعدة SQLite صالحة وغير محمية.';
    }
    return 'حدث خطأ أثناء الاستيراد: $s';
  }

  Widget _progress(ColorScheme cs) {
    final value = _total > 0 ? _done / _total : null;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(value: value),
          const SizedBox(height: 6),
          Text(
            _total > 0 ? 'جاري الاستيراد… $_done من $_total' : 'جاري التحضير…',
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: cs.surface,
        appBar: AppBar(
          title: const Text('استيراد مواد وأسعار'),
          backgroundColor: cs.primary,
          foregroundColor: cs.onPrimary,
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_showBundledImport) ...[
              Text(
                'يستورد هذا الخيار قاعدة مواد جاهزة مضمّنة داخل التطبيق (≈ 3500 صنف من أشهر منتجات السوق مع أسعارها). '
                'يفضل مراجعة الأسعار بعد الاستيراد لأن أسعار السوق تتغير.',
                style: TextStyle(color: cs.onSurfaceVariant, height: 1.35),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.08),
                  border: Border.all(color: cs.primary.withValues(alpha: 0.35)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.inventory_2_rounded, color: cs.primary),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'استعادة قاعدة المواد المضمّنة',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'إذا كان أحد الأصناف موجوداً مسبقاً بنفس الباركود، يُحدَّث اسمه وسعره وتصنيفه فقط (بدون تكرار)، وكميته لا تتغير.',
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: _busy ? null : _runBundledImport,
                      icon: const Icon(Icons.cloud_download_rounded),
                      label: const Text('استيراد المواد المضمّنة'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
            ],
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest,
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'استيراد من ملف Market POS',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'اختر ملف قاعدة Market POS (.db). المواد الجديدة تدخل بكمياتها، '
                    'والموجودة يُحدَّث اسمها وسعرها وتصنيفها فقط.',
                    style: TextStyle(
                      color: cs.onSurfaceVariant,
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _pickAndImport,
                    icon: const Icon(Icons.upload_file_rounded),
                    label: const Text('اختيار ملف'),
                  ),
                ],
              ),
            ),
            if (_busy) _progress(cs),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: cs.error, fontWeight: FontWeight.w600),
              ),
            ],
            if (_last != null) ...[
              const SizedBox(height: 14),
              _ResultCard(r: _last!),
            ],
          ],
        ),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({required this.r});
  final MarketPosImportResult r;

  /// أول 50 سطراً مرفوضاً تكفي للفهم؛ الباقي يُذكر عدده.
  static const _maxShown = 50;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final byReason = <MarketPosRejectReason, int>{};
    for (final x in r.rejections) {
      byReason[x.reason] = (byReason[x.reason] ?? 0) + 1;
    }
    final shown = r.rejections.take(_maxShown).toList();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'نتيجة الاستيراد',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text('السطور المقروءة: ${r.total}'),
          Text('مواد جديدة: ${r.inserted}'),
          if (r.stockRowsImported > 0)
            Text('منها بكمية افتتاحية: ${r.stockRowsImported}'),
          Text('مواد تم تحديثها: ${r.updated}'),
          Text('تصنيفات جديدة: ${r.createdCategories}'),
          Text('سطور لم تُستورد: ${r.skipped}'),
          if (r.negativeStockZeroed > 0)
            Text('كمية سالبة دخلت صفراً: ${r.negativeStockZeroed}'),
          if (byReason.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Text(
              'أسباب عدم الاستيراد',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            for (final e in byReason.entries)
              Text('• ${marketPosRejectReasonAr(e.key)}: ${e.value}'),
            const SizedBox(height: 8),
            for (final x in shown)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  'سطر ${x.row}: ${x.name.isEmpty ? '—' : x.name}'
                  '${x.barcode.isEmpty ? '' : ' (${x.barcode})'}'
                  ' — ${marketPosRejectReasonAr(x.reason)}',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ),
            if (r.rejections.length > _maxShown)
              Text(
                'و${r.rejections.length - _maxShown} سطراً آخر.',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
          ],
        ],
      ),
    );
  }
}
