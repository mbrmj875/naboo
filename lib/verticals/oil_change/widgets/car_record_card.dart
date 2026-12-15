import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../printing/car_sticker.dart';
import '../../../printing/car_sticker_printer.dart';
import '../../../printing/receipt_printer.dart' show PrintOutcome;
import '../../../printing/public_car.dart';
import '../../../printing/receipt_model.dart';
import '../../../services/print_settings_repository.dart';

/// «سجل السيارة» في تفاصيل السيارة: ملصق QR يفتح للزبون
/// `naboo.fun/c/{token}` (خطة سجل السيارة 3.7).
class CarRecordCard extends StatefulWidget {
  const CarRecordCard({
    super.key,
    required this.vehicleGlobalId,
    required this.plate,
  });

  final String vehicleGlobalId;

  /// اللوحة كاملة: الملصق على السيارة نفسها، فلا داعي لإخفائها.
  final String plate;

  @override
  State<CarRecordCard> createState() => _CarRecordCardState();
}

class _CarRecordCardState extends State<CarRecordCard> {
  String? _token;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    String? t;
    try {
      t = await CarPublicLinks.tokenFor(widget.vehicleGlobalId);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _token = t;
      _loading = false;
    });
  }

  void _say(String text) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  /// يجهّز الرمز ويرفع السجل، ثم يُرجع ما يُطبع على الملصق.
  Future<(CarStickerData, CarStickerDesign, String)> _prepare() async {
    final gid = widget.vehicleGlobalId;
    final token = await CarPublicLinks.ensureToken(gid);
    final uploaded = await CarPublicLinks.publishNow(gid);
    // الخادم قد يوحّد الرمز على رمز أقدم طبعه جهاز آخر.
    final active = await CarPublicLinks.tokenFor(gid) ?? token;
    if (!uploaded) {
      _say(
        'لا إنترنت الآن: الملصق يعمل للزبون بعد أول اتصال لهذا الجهاز.',
      );
    }
    final settings = await PrintSettingsRepository.instance.load();
    final design = ReceiptTemplates(settings.receiptTemplates).stickerDesign;
    final data = CarStickerData(
      url: PublicCarLink.url(active),
      storeName: settings.storeTitleLine.trim(),
      plate: widget.plate,
      logoBytes: settings.storeLogoBytes,
    );
    return (data, design, active);
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } catch (e) {
      _say('تعذّر: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  Future<void> _print() => _run(() async {
    final (data, design, token) = await _prepare();
    final conn = await LabelPrinterConnection.load();
    if (!conn.isConfigured) {
      _say('لا طابعة ملصقات مربوطة: فُتح الملصق PDF لتطبعه أو تشاركه.');
      await CarStickerPrinter.sharePdf(data, design);
      await CarPublicLinks.markPrinted(token);
      return;
    }
    final r = await CarStickerPrinter.print(data, design, conn);
    if (r.outcome == PrintOutcome.printed) {
      await CarPublicLinks.markPrinted(token);
      _say('طُبع ملصق السيارة.');
    } else {
      _say(r.message ?? 'تعذّرت طباعة الملصق.');
    }
  });

  Future<void> _share() => _run(() async {
    final (data, design, token) = await _prepare();
    await CarStickerPrinter.sharePdf(data, design);
    await CarPublicLinks.markPrinted(token);
  });

  Future<void> _copy() => _run(() async {
    final (data, _, _) = await _prepare();
    await Clipboard.setData(ClipboardData(text: data.url));
    _say('نُسخ رابط سجل السيارة.');
  });

  Future<void> _revoke() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('رمز جديد للسيارة؟'),
          content: const Text(
            'الملصق القديم لن يُظهر السجل لأحد بعد الآن، مثلاً إذا بيعت '
            'السيارة أو ضاع ملصقها. اطبع ملصقاً جديداً بعدها.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('أبطل الملصق القديم'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _run(() async {
      try {
        await CarPublicLinks.revoke(widget.vehicleGlobalId);
        _say('أُبطل الملصق القديم. اطبع ملصقاً جديداً.');
      } catch (_) {
        _say('يحتاج إنترنت: لم يُبطل الملصق القديم، حاول مرة أخرى.');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final has = _token != null;
    return Card(
      key: const Key('carRecordCard'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.qr_code_2_rounded, color: cs.primary),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'سجل السيارة للزبون',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                if (_busy)
                  const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _loading
                  ? '…'
                  : has
                  ? 'للسيارة ملصق. يتحدّث سجلها بعد كل غيار.'
                  : 'اطبع ملصقاً على السيارة: يمسحه الزبون فيرى غياراته '
                        'وموعد الغيار القادم.',
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const Key('carRecordPrint'),
                  onPressed: _busy || _loading ? null : _print,
                  icon: const Icon(Icons.print_rounded),
                  label: Text(has ? 'طباعة الملصق' : 'إنشاء الملصق وطباعته'),
                ),
                OutlinedButton.icon(
                  key: const Key('carRecordShare'),
                  onPressed: _busy || _loading ? null : _share,
                  icon: const Icon(Icons.picture_as_pdf_rounded),
                  label: const Text('PDF'),
                ),
                if (has)
                  OutlinedButton.icon(
                    key: const Key('carRecordCopy'),
                    onPressed: _busy ? null : _copy,
                    icon: const Icon(Icons.link_rounded),
                    label: const Text('نسخ الرابط'),
                  ),
                if (has)
                  TextButton.icon(
                    key: const Key('carRecordRevoke'),
                    onPressed: _busy ? null : _revoke,
                    icon: const Icon(Icons.autorenew_rounded),
                    label: const Text('رمز جديد'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
