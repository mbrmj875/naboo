// خطة الاستيراد، المرحلة 1: قراءة الأرقام كما يكتبها الناس في العراق.

/// نتيجة قراءة رقم من خلية.
class ParsedNumber {
  const ParsedNumber(this.value, {this.ambiguous = false, this.problem});

  static const empty = ParsedNumber(null);

  /// null = الخلية فارغة أو غير مقروءة (انظر [problem]).
  final double? value;

  /// قُرئ بافتراض يحتاج نظرة (مثل «1.500»: ألف وخمسمئة أم واحد ونصف؟).
  final bool ambiguous;

  /// سبب عدم القراءة، بالعربي.
  final String? problem;

  bool get isEmpty => value == null && problem == null;
}

/// نوع الحقل يحدد معنى «1.500».
enum NumberKind {
  /// مبلغ بالدينار: «1.500» = 1500 (الدينار بلا كسور عملياً).
  money,

  /// كمية: «1.500» = 1.5.
  quantity,
}

const _thousandWords = {'الف', 'ألف', 'آلاف', 'الاف', 'آلف', 'k'};
const _millionWords = {'مليون', 'ملايين', 'm'};
const _currencyWords = {'د.ع', 'دع', 'دينار', 'دنانير', 'iqd', 'id', 'ع.د'};

/// يقرأ «١٥٬٠٠٠ د.ع» و«15 الف» و«15,000» و«(500)» و«1.5E+4».
ParsedNumber parseImportNumber(
  String? raw, {
  NumberKind kind = NumberKind.money,
}) {
  if (raw == null) return ParsedNumber.empty;
  var s = _foldDigits(raw).trim().toLowerCase();
  if (s.isEmpty || s == '-' || s == '—') return ParsedNumber.empty;

  if (s.contains(r'$') || s.contains('دولار') || s.contains('usd')) {
    return const ParsedNumber(
      null,
      problem: 'السعر بالدولار — حوّله إلى دينار',
    );
  }

  var negative = false;
  if (s.startsWith('(') && s.endsWith(')')) {
    negative = true;
    s = s.substring(1, s.length - 1).trim();
  }

  for (final w in _currencyWords) {
    s = s.replaceAll(w, ' ');
  }

  var multiplier = 1.0;
  final words = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  final kept = <String>[];
  for (final w in words) {
    if (_thousandWords.contains(w)) {
      multiplier *= 1000;
    } else if (_millionWords.contains(w)) {
      multiplier *= 1000000;
    } else {
      kept.add(w);
    }
  }
  // «15الف» ملتصقة.
  if (kept.length == 1) {
    final m = RegExp(r'^([\d.,]+)(الف|ألف|k)$').firstMatch(kept.single);
    if (m != null) {
      kept[0] = m.group(1)!;
      multiplier *= 1000;
    }
  }
  s = kept.join();
  s = s.replaceAll(' ', '').replaceAll("'", '');

  if (s.startsWith('-')) {
    negative = !negative;
    s = s.substring(1);
  } else if (s.endsWith('-')) {
    negative = !negative;
    s = s.substring(0, s.length - 1);
  } else if (s.startsWith('+')) {
    s = s.substring(1);
  }
  if (s.isEmpty) {
    return const ParsedNumber(null, problem: 'ليس رقماً');
  }

  // علمي: 1.5E+4
  if (RegExp(r'^\d+(\.\d+)?e[+-]?\d+$').hasMatch(s)) {
    final v = double.tryParse(s);
    if (v == null) return const ParsedNumber(null, problem: 'ليس رقماً');
    return _finish(v * multiplier, negative);
  }

  if (!RegExp(r'^[\d.,]+$').hasMatch(s)) {
    return const ParsedNumber(null, problem: 'ليس رقماً');
  }

  var ambiguous = false;
  final hasDot = s.contains('.');
  final hasComma = s.contains(',');
  String normalized;
  if (hasDot && hasComma) {
    // الفاصل الأخير هو الكسر، والآخر للآلاف: 1,234.5 أو 1.234,5
    final lastDot = s.lastIndexOf('.');
    final lastComma = s.lastIndexOf(',');
    if (lastDot > lastComma) {
      normalized = s.replaceAll(',', '');
    } else {
      normalized = s.replaceAll('.', '').replaceAll(',', '.');
    }
  } else if (hasComma) {
    if (RegExp(r'^\d{1,3}(,\d{3})+$').hasMatch(s)) {
      normalized = s.replaceAll(',', '');
    } else if (RegExp(r'^\d+,\d{1,2}$').hasMatch(s)) {
      normalized = s.replaceAll(',', '.');
    } else {
      return const ParsedNumber(null, problem: 'رقم بفواصل غير مفهومة');
    }
  } else if (hasDot) {
    final dots = '.'.allMatches(s).length;
    if (dots > 1) {
      if (RegExp(r'^\d{1,3}(\.\d{3})+$').hasMatch(s)) {
        normalized = s.replaceAll('.', '');
      } else {
        return const ParsedNumber(null, problem: 'رقم بنقاط غير مفهومة');
      }
    } else if (RegExp(r'^\d{1,3}\.\d{3}$').hasMatch(s) &&
        kind == NumberKind.money &&
        multiplier == 1) {
      // «1.500» في عمود سعر: ألف وخمسمئة دينار على الأغلب.
      normalized = s.replaceAll('.', '');
      ambiguous = true;
    } else {
      normalized = s;
    }
  } else {
    normalized = s;
  }

  final v = double.tryParse(normalized);
  if (v == null) return const ParsedNumber(null, problem: 'ليس رقماً');
  final r = _finish(v * multiplier, negative);
  return ambiguous ? ParsedNumber(r.value, ambiguous: true) : r;
}

ParsedNumber _finish(double v, bool negative) {
  if (v.isNaN || v.isInfinite) {
    return const ParsedNumber(null, problem: 'ليس رقماً');
  }
  // بقايا الكسور العشرية من Excel: 14999.999999999998 ← 15000
  final rounded = (v * 1000).roundToDouble() / 1000;
  return ParsedNumber(negative ? -rounded : rounded);
}

/// أرقام عربية (٠-٩) وفارسية (۰-۹) إلى لاتينية، وفواصلها إلى , و .
String _foldDigits(String s) {
  final b = StringBuffer();
  for (final c in s.runes) {
    if (c >= 0x0660 && c <= 0x0669) {
      b.writeCharCode(0x30 + c - 0x0660);
    } else if (c >= 0x06F0 && c <= 0x06F9) {
      b.writeCharCode(0x30 + c - 0x06F0);
    } else if (c == 0x066B) {
      b.write('.'); // ٫ فاصل الكسر
    } else if (c == 0x066C || c == 0x060C) {
      b.write(','); // ٬ فاصل الآلاف و ، الفاصلة العربية
    } else if (c == 0x200F || c == 0x200E || c == 0x061C) {
      // علامات الاتجاه لا معنى لها في الرقم.
    } else {
      b.writeCharCode(c);
    }
  }
  return b.toString();
}

/// باركود كما هو: أرقام لاتينية، بلا مسافات. Excel يخزن الطويل علمياً
/// (6.281E+12) فيُرجَع رقماً كاملاً إن أمكن.
String normalizeBarcode(String? raw) {
  if (raw == null) return '';
  var s = _foldDigits(raw).trim().replaceAll(RegExp(r'\s+'), '');
  if (RegExp(r'^\d+(\.\d+)?[eE]\+\d+$').hasMatch(s)) {
    final v = double.tryParse(s);
    if (v != null && v < 1e18) s = v.toStringAsFixed(0);
  } else if (RegExp(r'^\d+\.0+$').hasMatch(s)) {
    s = s.substring(0, s.indexOf('.'));
  }
  return s;
}
