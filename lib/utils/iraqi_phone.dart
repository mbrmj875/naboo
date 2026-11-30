import 'arabic_search_match.dart' show digitsOnly;

/// عرض رقم الهاتف بالصيغة العراقية المحلية: ‎+9647701234567 ← 07701234567.
///
/// الأرقام تُخزَّن بصيغ مختلفة (‎+964، 00964، 964، 07، أو بلا صفر)، وهذه
/// للعرض والطباعة فقط؛ التخزين والمطابقة تبقى في [CustomerValidation].
abstract final class IraqiPhone {
  /// الصيغة المحلية، أو النص كما هو إن لم يكن رقماً عراقياً.
  static String local(String? raw) {
    final t = (raw ?? '').trim();
    if (t.isEmpty) return '';
    // نص فيه حروف (مثل «لا يوجد») يبقى كما هو.
    if (RegExp(r'[^\d\s+\-()٠-٩۰-۹]').hasMatch(t)) return t;
    var d = digitsOnly(t);
    if (d.isEmpty) return t;
    // مكتوب محلياً أصلاً (07…، وقد يكون بمسافات صاحب المحل): يبقى كما هو.
    if (d.startsWith('0') && !d.startsWith('00')) return t;
    if (d.startsWith('00964')) {
      d = d.substring(5);
    } else if (d.startsWith('964') && d.length >= 11) {
      d = d.substring(3);
    } else if (t.startsWith('+') || t.startsWith('00')) {
      // رقم دولي لبلد آخر: يبقى كما كُتب.
      return t;
    }
    if (d.startsWith('0')) return d;
    // جوال بلا صفر (7xxxxxxxxx) أو أرضي بلا صفر (1xxxxxxx بغداد…).
    return '0$d';
  }

  /// للطباعة: الصيغة المحلية، والجوال مقسّماً «0770 123 4567» ليُقرأ بسهولة.
  /// ما كتبه صاحب المحل بمسافاته يبقى كما هو.
  static String pretty(String? raw) {
    final l = local(raw);
    if (!RegExp(r'^07\d{9}$').hasMatch(l)) return l;
    // مسافة لا تنكسر: الرقم يبقى في سطر واحد داخل المربعات الضيقة.
    const nb = '\u00A0';
    return '${l.substring(0, 4)}$nb${l.substring(4, 7)}$nb${l.substring(7)}';
  }
}
