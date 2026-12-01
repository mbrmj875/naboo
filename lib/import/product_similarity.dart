// خطة الاستيراد، المرحلة 2: المكرر بالتشابه، التصنيف المقترح، والعبوة من الاسم.
//
// كله على الجهاز وبقواعد ثابتة، ولا شيء يُحفظ بلا رؤية صاحب المحل:
// - مادة مشابهة في المحل تظهر خياراً للدمج، والافتراضي مادة جديدة.
// - التصنيف المقترح يأتي من تصنيف مواد المحل المشابهة فقط، ويُعلَّم «مقترح».
// - العبوة من الاسم بكلمة عبوة صريحة فقط («كارتون 24»، «24 حبة»، «× 12»).
//
// المطابقة تستعمل كلمات المساعد نفسها (اللزوجة كلمة واحدة، «5W-30» = «5w30»)،
// فتطابق كتالوج الزيوت في المحل كما يطابقه المساعد عند قراءة فاتورة المورّد.

import '../assistant/data/oil_query_normalize.dart';
import '../assistant/exec/assistant_name_match.dart';
import 'normalizers/packs.dart';

/// مادة من المحل للمقارنة.
class SimilarCandidate<T> {
  SimilarCandidate(this.item, this.name, this.categoryId);

  final T item;
  final String name;
  final int? categoryId;
  late final Set<String> tokens = AssistantNameMatch.tokens(name);
  late final Set<String> numbers = _numbers(name);
  late final String? viscosity = OilQueryNormalize.viscosityOf(name);
}

/// فهرس مواد المحل بالكلمات، يُبنى مرة واحدة لكل معاينة.
class ProductSimilarityIndex<T> {
  ProductSimilarityIndex(Iterable<SimilarCandidate<T>> items) {
    for (final c in items) {
      if (c.tokens.isEmpty) continue;
      _all.add(c);
      for (final t in c.tokens) {
        _byToken.putIfAbsent(t, () => []).add(c);
      }
    }
  }

  final _all = <SimilarCandidate<T>>[];
  final _byToken = <String, List<SimilarCandidate<T>>>{};

  /// درجة الدمج: اسمان لصنف واحد كُتبا بشكلين.
  static const mergeAt = 0.75;

  /// درجة التصنيف: مواد من العائلة نفسها.
  static const categoryAt = 0.5;

  bool get isEmpty => _all.isEmpty;

  /// المرشحون الذين يشاركون الاسم كلمة واحدة على الأقل، مع درجاتهم.
  /// [sameViscosity]: للدمج، لزوجتان مختلفتان صنفان مختلفان. للتصنيف لا:
  /// «شل هيلكس 10W-40» من عائلة «شل هيلكس 5W-40».
  List<(SimilarCandidate<T>, double)> _scored(
    String name, {
    bool sameViscosity = true,
  }) {
    final tokens = AssistantNameMatch.tokens(name);
    if (tokens.isEmpty) return const [];
    final nums = _numbers(name);
    final visc = OilQueryNormalize.viscosityOf(name);
    final seen = <SimilarCandidate<T>>{};
    final out = <(SimilarCandidate<T>, double)>[];
    for (final t in tokens) {
      final list = _byToken[t];
      if (list == null) continue;
      // كلمة شائعة جداً (مثل «زيت» في محل زيوت) لا تكفي وحدها لجمع مرشحين.
      if (list.length > 400 && tokens.length > 1) continue;
      for (final c in list) {
        if (!seen.add(c)) continue;
        if (sameViscosity &&
            visc != null &&
            c.viscosity != null &&
            visc != c.viscosity) {
          continue;
        }
        final inter = tokens.intersection(c.tokens).length;
        final s =
            inter /
            (tokens.length > c.tokens.length ? tokens.length : c.tokens.length);
        out.add((c, s));
      }
    }
    out.sort((a, b) => b.$2.compareTo(a.$2));
    // الأرقام (الحجم، المقاس) تُحسب بعد الترتيب: يُستبعد ما يختلف رقمه للدمج فقط.
    return [
      for (final e in out) (e.$1, setEquals(nums, e.$1.numbers) ? e.$2 : -e.$2),
    ];
  }

  /// مادة واحدة مشابهة بوضوح تصلح للدمج، أو null.
  ///
  /// [exclude]: مواد طابقها السطر فعلاً (لا تُعرض كمشابهة).
  T? mergeCandidate(String name, {bool Function(T item)? exclude}) {
    final scored = [
      for (final e in _scored(name))
        if (e.$2 > 0 && (exclude == null || !exclude(e.$1.item))) e,
    ];
    if (scored.isEmpty) return null;
    final best = scored.first;
    if (best.$2 < mergeAt) return null;
    final runnerUp = scored.length > 1 ? scored[1].$2 : 0.0;
    if (best.$2 - runnerUp < 0.2) return null;
    if (_extraWordIsVariant(AssistantNameMatch.tokens(name), best.$1.tokens)) {
      return null;
    }
    return best.$1.item;
  }

  /// اسم يزيد على الآخر بكلمة نادرة في المحل صنفٌ آخر لا كتابة أخرى:
  /// «فلتر زيت كامري هايبرد» ليست «فلتر زيت كامري» (اختبار المحاكي 2026-12-01).
  /// أما الكلمة الشائعة («زيت» في محل زيوت) فلا تفرّق، فيبقى الدمج مقترحاً.
  bool _extraWordIsVariant(Set<String> a, Set<String> b) {
    final Set<String> extra;
    if (a.length > b.length && a.containsAll(b)) {
      extra = a.difference(b);
    } else if (b.length > a.length && b.containsAll(a)) {
      extra = b.difference(a);
    } else {
      return false;
    }
    // شائعة: في مادتين على الأقل، وفي 5% من مواد المحل الكبير.
    final common = _all.length * 0.05 > 2 ? _all.length * 0.05 : 2;
    return extra.any((t) => (_byToken[t]?.length ?? 0) < common);
  }

  /// تصنيف تتفق عليه أقرب مواد المحل (حتى 3)، أو null إن اختلفت أو بَعُدت.
  int? suggestCategory(String name) {
    final near = [
      for (final e in _scored(name, sameViscosity: false))
        if (e.$2.abs() >= categoryAt && e.$1.categoryId != null) e,
    ].take(3).toList();
    if (near.isEmpty) return null;
    final cat = near.first.$1.categoryId;
    for (final e in near) {
      if (e.$1.categoryId != cat) return null;
    }
    return cat;
  }
}

/// العبوة من اسم المادة: «بيبسي علب كارتون 24»، «مناديل (12 حبة)»، «ماء × 12».
/// يعيد العبوة والاسم بلا جزء العبوة، أو null إن لم توجد كلمة عبوة صريحة.
({ParsedPack pack, String name})? packFromName(String name) {
  final s = _digitsOnly(name);
  final patterns = [
    // كلمة عبوة ثم عدد: «كارتون 24»، «كرتونة × 12»، «باكيت (6 حبة)»
    RegExp(
      r'[(\[]?\s*(كارتونة|كارتونه|كارتون|كرتونة|كرتونه|كرتون|صندوق|باكيت|باكت|شدة|شده|ربطة|ربطه|ctn|carton|box|pack)\s*[x×*:\-]?\s*\(?\s*(\d{1,4})\s*(?:حبة|حبه|قطعة|قطعه|pcs|pc)?\s*\)?\s*[)\]]?',
      caseSensitive: false,
    ),
    // عدد ثم حبة: «24 حبة»، «(12 قطعة)»
    RegExp(
      r'[(\[]?\s*(\d{1,4})\s*(حبة|حبه|قطعة|قطعه|pcs)\s*[)\]]?',
      caseSensitive: false,
    ),
    // علامة الضرب ثم عدد في آخر الاسم: «ماء نستله × 12»
    RegExp(r'\s[x×*]\s*(\d{1,4})\s*$', caseSensitive: false),
  ];
  for (var i = 0; i < patterns.length; i++) {
    final m = patterns[i].firstMatch(s);
    if (m == null) continue;
    final String unitWord;
    final String count;
    switch (i) {
      case 0:
        unitWord = m.group(1)!;
        count = m.group(2)!;
      case 1:
        unitWord = 'كارتون';
        count = m.group(1)!;
      default:
        unitWord = 'كارتون';
        count = m.group(1)!;
    }
    final pack = parsePack('$unitWord $count');
    if (pack == null) continue;
    final rest = '${s.substring(0, m.start)} ${s.substring(m.end)}'
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (rest.isEmpty) return null;
    return (pack: pack, name: rest);
  }
  return null;
}

bool setEquals(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

Set<String> _numbers(String name) {
  final s = _digitsOnly(name);
  // اللزوجة تُقارن وحدها؛ الأرقام الباقية حجم أو مقاس أو عدد.
  final noVisc = s.replaceAll(
    RegExp(
      r'(?<!\d)\d{1,2}\s*(?:w|دبليو)\s*[-/]?\s*\d{1,2}(?!\d)',
      caseSensitive: false,
    ),
    ' ',
  );
  return {
    for (final m in RegExp(r'\d+(?:\.\d+)?').allMatches(noVisc))
      _trimZero(m.group(0)!),
  };
}

String _trimZero(String n) =>
    n.contains('.') ? n.replaceFirst(RegExp(r'\.?0+$'), '') : n;

String _digitsOnly(String s) {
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
