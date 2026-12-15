import 'package:flutter/foundation.dart';

import '../../../utils/invoice_barcode.dart';

/// قرارات توجيه قارئ الباركود (HID) في تخصص الدهن.
///
/// - خارج البطاقة: المنتج يذهب إلى البيع المباشر.
/// - على البطاقة: المنتج يُضاف للبطاقة، ولا انتقال.
/// - ملصق السيارة (`naboo.fun/c/{token}`): بطاقة غيار جديدة.
/// - الشاشات ذات حقل الباركود الخاص: تأخذ المسح بنفسها.
enum OilScanKind {
  /// باركود منتج (أو رمز مجهول يُعامل كمنتج).
  product,

  /// رمز ليس منتجاً: إيصال، دين، رابط فاتورة، ملصق سيارة، أي رابط.
  link,
}

abstract final class OilScanRouting {
  OilScanRouting._();

  static final RegExp _carToken = RegExp(r'^[A-Za-z0-9]{22,64}$');

  /// رمز ملصق السيارة من `https://naboo.fun/c/{token}`، وإلا null.
  static String? carStickerToken(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || !uri.hasScheme) return null;
    if (uri.scheme != 'https' && uri.scheme != 'http') return null;
    final host = uri.host.toLowerCase();
    if (host != 'naboo.fun' && host != 'www.naboo.fun') return null;
    final seg = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (seg.length != 2 || seg.first != 'c') return null;
    return _carToken.hasMatch(seg[1]) ? seg[1] : null;
  }

  /// المنتج يُعالج في الشاشة؛ ما سواه يمرّ إلى موجّه الرئيسية.
  static OilScanKind classify(String raw) {
    final code = raw.trim();
    if (tryParseInvoiceIdFromBarcode(code) != null) return OilScanKind.link;
    if (tryParseCustomerDebtIdFromScannedText(code) != null) {
      return OilScanKind.link;
    }
    final uri = Uri.tryParse(code);
    if (uri != null && uri.hasScheme && code.contains(':')) {
      return OilScanKind.link;
    }
    return OilScanKind.product;
  }

  /// هل تأخذ بطاقة الغيار الظاهرة هذا المسح؟
  ///
  /// `null` = لا (يمرّ إلى الموجّه). `true` = أضِفه للبطاقة.
  /// `false` = البطاقة مشغولة (حفظ/تحميل): يُبتلع المسح ولا يُفتح البيع
  /// المباشر فوق البطاقة.
  static bool? cardTakes(String raw, {required bool busy}) {
    if (classify(raw) != OilScanKind.product) return null;
    return !busy;
  }
}

/// مسوحات تنتظر شاشة البيع المباشر: الموجّه يضعها ثم يفتح الشاشة،
/// والشاشة تسحبها حين تظهر (جديدة أو عائدة من تحت صفحة أخرى).
class OilDirectSaleScans extends ChangeNotifier {
  OilDirectSaleScans._();

  static final OilDirectSaleScans instance = OilDirectSaleScans._();

  final List<String> _pending = [];

  @visibleForTesting
  List<String> get pending => List.unmodifiable(_pending);

  void enqueue(String barcode) {
    final code = barcode.trim();
    if (code.isEmpty) return;
    _pending.add(code);
    notifyListeners();
  }

  List<String> drain() {
    final out = List<String>.of(_pending);
    _pending.clear();
    return out;
  }
}
