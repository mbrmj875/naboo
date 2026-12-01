// خطة الاستيراد، المرحلة 1: قراءة العبوة («كارتون 24»، «درزن»).

/// عبوة الشراء: اسمها وكم حبة فيها.
class ParsedPack {
  const ParsedPack(this.unitName, this.factor);

  final String unitName;
  final double factor;

  @override
  bool operator ==(Object other) =>
      other is ParsedPack &&
      other.unitName == unitName &&
      other.factor == factor;

  @override
  int get hashCode => Object.hash(unitName, factor);

  @override
  String toString() => '$unitName × $factor';
}

const _packNames = <String, String>{
  'كارتون': 'كارتون',
  'كارتونة': 'كارتون',
  'كرتون': 'كارتون',
  'كرتونة': 'كارتون',
  'كرتونه': 'كارتون',
  'صندوق': 'صندوق',
  'باكيت': 'باكيت',
  'باكت': 'باكيت',
  'باكيج': 'باكيت',
  'علبة': 'علبة',
  'علبه': 'علبة',
  'شدة': 'شدة',
  'شده': 'شدة',
  'ربطة': 'ربطة',
  'ربطه': 'ربطة',
  'كيس': 'كيس',
  'سيت': 'سيت',
  'طقم': 'طقم',
  'درزن': 'درزن',
  'دزينة': 'درزن',
  'دزينه': 'درزن',
  'ctn': 'كارتون',
  'carton': 'كارتون',
  'box': 'صندوق',
  'pack': 'باكيت',
};

/// يقرأ عبوة من نص مثل «كارتون 24» أو «24 حبة» أو «كرتونة × 12» أو «درزن».
/// يعيد null إن لم يجد عبوة واضحة (لا يخمّن).
ParsedPack? parsePack(String? raw) {
  if (raw == null) return null;
  final s = _digits(raw).trim().toLowerCase();
  if (s.isEmpty) return null;

  // «كارتون 24» / «كارتون×24» / «كارتون (24 حبة)»
  final named = RegExp(
    r'^([؀-ۿa-z]+)\s*[x×*(:\-]?\s*(\d+(?:\.\d+)?)\s*(?:حبة|حبه|قطعة|قطعه|pcs|pc)?\s*\)?$',
  ).firstMatch(s);
  if (named != null) {
    final unit = _packNames[named.group(1)!];
    final n = double.tryParse(named.group(2)!);
    if (unit != null && n != null && n > 1) return ParsedPack(unit, n);
  }

  // «24 حبة» أو «24 × كارتون»
  final countFirst = RegExp(
    r'^(\d+(?:\.\d+)?)\s*(?:حبة|حبه|قطعة|قطعه|pcs|pc)?\s*[x×*]?\s*([؀-ۿa-z]+)?$',
  ).firstMatch(s);
  if (countFirst != null) {
    final n = double.tryParse(countFirst.group(1)!);
    final word = countFirst.group(2);
    final unit = word == null ? 'كارتون' : _packNames[word];
    if (n != null && n > 1 && unit != null) return ParsedPack(unit, n);
  }

  final alone = _packNames[s];
  if (alone == 'درزن') return const ParsedPack('درزن', 12);
  return null;
}

String _digits(String s) {
  final b = StringBuffer();
  for (final c in s.runes) {
    if (c >= 0x0660 && c <= 0x0669) {
      b.writeCharCode(0x30 + c - 0x0660);
    } else if (c >= 0x06F0 && c <= 0x06F9) {
      b.writeCharCode(0x30 + c - 0x06F0);
    } else {
      b.writeCharCode(c);
    }
  }
  return b.toString();
}
