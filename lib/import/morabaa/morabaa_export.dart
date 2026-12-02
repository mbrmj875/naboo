// خطة الاستيراد، المرحلة م.1: نتيجة «ناقل نابو» من برنامج المربع.
//
// السكربت `assets/migration/naboo_morabaa_export.ps1` يقرأ قاعدة المربع
// (SELECT فقط) ويكتب result.json وملفات CSV. هنا قراءة النتيجة فقط؛
// التشغيل في `morabaa_runner_io.dart` (ويندوز).

import 'dart:convert';

import 'morabaa_runner_stub.dart'
    if (dart.library.io) 'morabaa_runner_io.dart'
    as runner;

class MorabaaTotals {
  const MorabaaTotals({
    this.products = 0,
    this.stockQty = 0,
    this.customers = 0,
    this.customersBalance = 0,
    this.suppliers = 0,
    this.suppliersBalance = 0,
    this.other = 0,
    this.usdRate,
    this.usdItems = 0,
    this.usdAccounts = 0,
    this.packedItems = 0,
  });

  final int products;
  final double stockQty;
  final int customers;
  final double customersBalance;
  final int suppliers;
  final double suppliersBalance;
  final int other;

  /// سعر الدولار في المربع نفسه (Currencys.Price)، به حُوّلت المبالغ.
  final double? usdRate;
  final int usdItems;
  final int usdAccounts;

  /// مواد بكارتون أو دبة: صارت وحدة أساسية + عبوة.
  final int packedItems;
}

class MorabaaExport {
  const MorabaaExport({
    required this.ok,
    this.error,
    this.messageAr,
    this.database,
    this.version,
    this.files = const {},
    this.totals = const MorabaaTotals(),
    this.otherTypes = const [],
    this.warnings = const [],
    this.details = const [],
  });

  final bool ok;
  final String? error;
  final String? messageAr;
  final String? database;

  /// آخر ترحيل في `__EFMigrationsHistory` (إصدار المربع).
  final String? version;

  /// products / customers / suppliers / other ← المسار الكامل.
  final Map<String, String> files;
  final MorabaaTotals totals;

  /// أنواع حسابات لم تُعرف زبوناً ولا مورداً (صندوق، مصروف…).
  final List<String> otherTypes;
  final List<String> warnings;

  /// ما جرّبه الناقل (المجلدات، النسخ، الأخطاء) بلا كلمات سر — للدعم.
  final List<String> details;

  static const _fallback =
      'تعذّرت القراءة من المربع. صدّر من المربع إلى Excel ثم اختر الملف.';

  /// [dir]: مجلد النتيجة، لتصير أسماء الملفات مسارات كاملة.
  static MorabaaExport parse(String jsonText, String dir) {
    Object? j;
    try {
      j = jsonDecode(jsonText);
    } catch (_) {
      return const MorabaaExport(
        ok: false,
        error: 'bad_result',
        messageAr: _fallback,
      );
    }
    if (j is! Map) {
      return const MorabaaExport(
        ok: false,
        error: 'bad_result',
        messageAr: _fallback,
      );
    }
    if (j['ok'] != true) {
      return MorabaaExport(
        ok: false,
        error: '${j['error'] ?? 'error'}',
        messageAr: (j['message'] as String?)?.trim().isNotEmpty == true
            ? j['message'] as String
            : _fallback,
        details: _list(j['details']),
      );
    }
    final files = <String, String>{};
    final f = j['files'];
    if (f is Map) {
      for (final e in f.entries) {
        final name = e.value;
        // اسم ملف فقط داخل المجلد، لا مسار.
        if (name is String && RegExp(r'^[a-z_]+\.csv$').hasMatch(name)) {
          final sep = dir.endsWith(r'\') || dir.endsWith('/') ? '' : _sep(dir);
          files['${e.key}'] = '$dir$sep$name';
        }
      }
    }
    final t = j['totals'] is Map ? j['totals'] as Map : const {};
    double d(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    int i(Object? v) => d(v).round();

    return MorabaaExport(
      ok: true,
      database: j['database'] as String?,
      version: j['version'] as String?,
      files: files,
      totals: MorabaaTotals(
        products: i(t['products']),
        stockQty: d(t['stock_qty']),
        customers: i(t['customers']),
        customersBalance: d(t['customers_balance']),
        suppliers: i(t['suppliers']),
        suppliersBalance: d(t['suppliers_balance']),
        other: i(t['other']),
        usdRate: t['usd_rate'] == null ? null : d(t['usd_rate']),
        usdItems: i(t['usd_items']),
        usdAccounts: i(t['usd_accounts']),
        packedItems: i(t['packed_items']),
      ),
      otherTypes: _list(j['other_types']),
      warnings: _list(j['warnings']),
      details: _list(j['details']),
    );
  }

  // ConvertTo-Json يكتب مصفوفة من عنصر واحد نصاً مفرداً.
  static List<String> _list(Object? v) {
    final xs = v is List ? v : (v == null ? const [] : [v]);
    return [
      for (final x in xs)
        if ('$x'.trim().isNotEmpty) '$x'.trim(),
    ];
  }

  static String _sep(String dir) => dir.contains(r'\') ? r'\' : '/';
}

abstract final class MorabaaBridge {
  /// الناقل على ويندوز فقط (المربع برنامج ويندوز).
  static bool get supported => runner.morabaaSupported;

  /// يشغّل السكربت وينتظر النتيجة (حتى 5 دقائق).
  static Future<MorabaaExport> run() => runner.runMorabaaExport();

  static Future<List<int>> readFile(String path) =>
      runner.readMorabaaFile(path);
}
