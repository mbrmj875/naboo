// خطة الاستيراد، المرحلة 5: «أرسل الملف من الكمبيوتر».
// يعرض رمزاً لمرة واحدة (و QR يملؤه تلقائياً)، ويسأل الخادم كل ثانيتين،
// فإذا وصل الملف نزّله وحذفه من الخادم وعاد به إلى شاشة الاستيراد.

import 'dart:async';

import 'package:barcode_widget/barcode_widget.dart';
import 'package:flutter/material.dart';

import '../../theme/app_spacing.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';
import '../incoming/incoming_import_file.dart';
import '../incoming/qr_upload_client.dart';

class QrUploadScreen extends StatefulWidget {
  const QrUploadScreen({super.key});

  /// يفتح الشاشة ويعيد الملف إن وصل.
  static Future<ImportIncomingFile?> open(BuildContext context) =>
      Navigator.of(context).push<ImportIncomingFile>(
        MaterialPageRoute(builder: (_) => const QrUploadScreen()),
      );

  @override
  State<QrUploadScreen> createState() => _QrUploadScreenState();
}

class _QrUploadScreenState extends State<QrUploadScreen> {
  static const _poll = Duration(seconds: 2);

  String? _code;
  DateTime? _expiresAt;
  String? _error;
  bool _expired = false;
  bool _receiving = false;
  Timer? _timer;
  Timer? _clock;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    unawaited(_newCode());
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _clock?.cancel();
    super.dispose();
  }

  Future<void> _newCode() async {
    _timer?.cancel();
    setState(() {
      _code = null;
      _error = null;
      _expired = false;
    });
    try {
      final c = await QrUploadClient.create();
      if (!mounted) return;
      setState(() {
        _code = c.code;
        _expiresAt = c.expiresAt;
      });
      _timer = Timer.periodic(_poll, (_) => unawaited(_check()));
    } on QrUploadException catch (e) {
      if (mounted) setState(() => _error = e.messageAr);
    }
  }

  Future<void> _check() async {
    final code = _code;
    if (code == null || _checking || _receiving) return;
    _checking = true;
    try {
      final s = await QrUploadClient.status(code);
      if (!mounted) return;
      switch (s.state) {
        case QrUploadState.waiting:
          break;
        case QrUploadState.expired:
        case QrUploadState.gone:
          _timer?.cancel();
          setState(() => _expired = true);
        case QrUploadState.ready:
          _timer?.cancel();
          setState(() => _receiving = true);
          try {
            final f = await QrUploadClient.take(code, s);
            if (mounted) Navigator.of(context).pop(f);
          } on QrUploadException catch (e) {
            if (mounted) {
              setState(() {
                _receiving = false;
                _error = e.messageAr;
              });
            }
          }
      }
    } catch (_) {
      // انقطاع مؤقت: المحاولة التالية بعد ثانيتين.
    } finally {
      _checking = false;
    }
  }

  String get _remaining {
    final e = _expiresAt;
    if (e == null) return '';
    final d = e.difference(DateTime.now());
    if (d.isNegative) return '0:00';
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = OilChangeFormTheme.wrap(context, Theme.of(context));
    return Theme(
      data: theme,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(builder: _body),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    final ink = OilChangeFormTheme.emphasisText(context);
    final code = _code;
    final timeUp = _expired ||
        (_expiresAt != null && _expiresAt!.isBefore(DateTime.now()));
    Widget content;
    if (_error != null && code == null) {
      content = Column(
        children: [
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: AppSpacing.md),
          FilledButton.icon(
            onPressed: _newCode,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('حاول مجدداً'),
          ),
        ],
      );
    } else if (code == null) {
      content = const Padding(
        padding: EdgeInsets.all(AppSpacing.xl),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (_receiving) {
      content = Column(
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: AppSpacing.md),
          Text(
            'وصل الملف. جاري تنزيله…',
            style: TextStyle(color: ink, fontWeight: FontWeight.w800),
          ),
        ],
      );
    } else if (timeUp) {
      content = Column(
        children: [
          Text(
            'انتهت صلاحية الرمز.',
            style: TextStyle(color: ink, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: AppSpacing.md),
          FilledButton.icon(
            onPressed: _newCode,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('رمز جديد'),
          ),
        ],
      );
    } else {
      final shown = '${code.substring(0, 4)}-${code.substring(4)}';
      content = Column(
        children: [
          Text(
            'على الكمبيوتر افتح',
            style: TextStyle(color: sec),
          ),
          SelectableText(
            QrUploadClient.pageHost,
            textDirection: TextDirection.ltr,
            style: TextStyle(
              color: gold,
              fontSize: 22,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text('واكتب الرمز', style: TextStyle(color: sec)),
          const SizedBox(height: AppSpacing.xs),
          Semantics(
            label: 'الرمز ${code.split('').join(' ')}',
            child: ExcludeSemantics(
              child: Text(
                shown,
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  color: ink,
                  fontSize: 34,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 4,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Container(
            padding: const EdgeInsets.all(AppSpacing.sm),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
            ),
            child: BarcodeWidget(
              barcode: Barcode.qrCode(),
              data: QrUploadClient.pageUrl(code),
              width: 170,
              height: 170,
              color: Colors.black,
              backgroundColor: Colors.white,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'أو امسح الرمز من جهاز فيه الملف',
            style: TextStyle(color: sec, fontSize: 13),
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                'ننتظر الملف… يبقى الرمز $_remaining',
                style: TextStyle(color: sec),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(_error!, style: TextStyle(color: theme(context).error)),
          ],
        ],
      );
    }
    return Scaffold(
      appBar: OilChangeFormTheme.appBar(
        context: context,
        title: 'أرسل الملف من الكمبيوتر',
        actions: const [],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            OilChangeRoyalCard.section(
              context: context,
              title: 'الرمز لمرة واحدة',
              icon: Icons.qr_code_2_rounded,
              children: [content],
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              'يصل الملف إلى هذا الهاتف وتراه قبل حفظ أي شيء. يُحذف من '
              'خوادمنا فور وصوله، أو خلال 24 ساعة إن لم يصل.',
              style: TextStyle(color: sec, height: 1.45),
            ),
          ],
        ),
      ),
    );
  }

  ColorScheme theme(BuildContext context) => Theme.of(context).colorScheme;
}
