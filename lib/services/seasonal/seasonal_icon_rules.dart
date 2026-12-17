// قواعد أيقونة المناسبات: دوال نقية بلا شبكة ولا تخزين.
//
// نفس منطق لوحة الإدارة (admin-web/lib/seasonal-icon.ts) بالترتيب نفسه.
// خطة: docs/specs/seasonal_app_icon_plan_ar.md

/// الأيقونة الظاهرة. [key] هو اسمها في الإعداد وفي ملفات الأيقونات.
enum SeasonalOccasion {
  original('default'),
  newYear('new_year'),
  ramadan('ramadan'),
  eidFitr('eid_fitr');

  const SeasonalOccasion(this.key);
  final String key;

  bool get isSeasonal => this != SeasonalOccasion.original;
}

class SeasonalGreeting {
  const SeasonalGreeting({required this.title, required this.body});
  final String title;
  final String body;
}

const int seasonalGreetingTitleMax = 60;
const int seasonalGreetingBodyMax = 300;

/// النصوص الجاهزة، تُستعمل إن لم يكتب المالك نصاً في اللوحة.
const Map<SeasonalOccasion, SeasonalGreeting> defaultSeasonalGreetings = {
  SeasonalOccasion.newYear: SeasonalGreeting(
    title: 'سنة جديدة سعيدة',
    body: 'كل عام وأنتم بخير، نتمنى لكم سنة مليئة بالخير والرزق. فريق نابو',
  ),
  SeasonalOccasion.ramadan: SeasonalGreeting(
    title: 'رمضان كريم',
    body: 'تقبّل الله صيامكم، وأعانكم على عملكم في هذا الشهر الفضيل. فريق نابو',
  ),
  SeasonalOccasion.eidFitr: SeasonalGreeting(
    title: 'عيد فطر مبارك',
    body: 'كل عام وأنتم بخير، عيدكم سعيد ورزقكم وفير. فريق نابو',
  ),
};

/// بغداد على +03:00 طوال السنة (لا توقيت صيفي منذ 2008).
const Duration baghdadOffset = Duration(hours: 3);

/// إعداد `seasonal` داخل `app_remote_config.config`.
class SeasonalConfig {
  const SeasonalConfig({
    required this.kill,
    required this.newYearEnabled,
    required this.ramadanOn,
    required this.eidUntil,
    required this.greetings,
    this.ramadanChangedAt,
  });

  final bool kill;
  final bool newYearEnabled;
  final bool ramadanOn;

  /// لحظة آخر تشغيل أو إطفاء لرمضان، تميّز كل موسم عن الذي قبله.
  final DateTime? ramadanChangedAt;

  /// نهاية أيام العيد (UTC)، تحسبها لوحة الإدارة عند إطفاء رمضان.
  final DateTime? eidUntil;
  final Map<SeasonalOccasion, SeasonalGreeting> greetings;

  /// بلا إعداد من الخادم: رأس السنة مفعّل، والباقي مطفأ.
  static const SeasonalConfig fallback = SeasonalConfig(
    kill: false,
    newYearEnabled: true,
    ramadanOn: false,
    eidUntil: null,
    greetings: defaultSeasonalGreetings,
  );

  SeasonalGreeting greetingFor(SeasonalOccasion o) =>
      greetings[o] ?? defaultSeasonalGreetings[o]!;

  /// قراءة آمنة: أي قيمة ناقصة أو مكسورة ← القيمة الآمنة.
  static SeasonalConfig fromJson(Object? raw) {
    if (raw is! Map) return fallback;
    Map m(Object? v) => v is Map ? v : const {};
    String str(Object? v, int max) {
      if (v is! String) return '';
      final t = v.trim();
      return t.length > max ? t.substring(0, max) : t;
    }

    DateTime? date(Object? v) {
      if (v is! String || v.isEmpty) return null;
      return DateTime.tryParse(v)?.toUtc();
    }

    final gr = m(raw['greetings']);
    final greetings = <SeasonalOccasion, SeasonalGreeting>{};
    for (final o in defaultSeasonalGreetings.keys) {
      final g = m(gr[o.key]);
      final d = defaultSeasonalGreetings[o]!;
      final title = str(g['title'], seasonalGreetingTitleMax);
      final body = str(g['body'], seasonalGreetingBodyMax);
      greetings[o] = SeasonalGreeting(
        title: title.isEmpty ? d.title : title,
        body: body.isEmpty ? d.body : body,
      );
    }
    return SeasonalConfig(
      kill: raw['kill'] == true,
      newYearEnabled: m(raw['new_year'])['enabled'] != false,
      ramadanOn: m(raw['ramadan'])['on'] == true,
      ramadanChangedAt: date(m(raw['ramadan'])['changed_at']),
      eidUntil: date(m(raw['eid_fitr'])['until']),
      greetings: greetings,
    );
  }
}

/// تاريخ بغداد (السنة والشهر واليوم والساعة في حقول UTC).
DateTime _baghdadWall(DateTime now) => now.toUtc().add(baghdadOffset);

/// منتصف ليل بغداد لهذا اليوم، كلحظة UTC.
DateTime _baghdadMidnight(int y, int m, int d) =>
    DateTime.utc(y, m, d).subtract(baghdadOffset);

/// فترة رأس السنة ثابتة: 25/12 إلى 5/1 واليومان داخلها، بتوقيت بغداد.
bool isNewYearPeriod(DateTime now) {
  final b = _baghdadWall(now);
  return (b.month == 12 && b.day >= 25) || (b.month == 1 && b.day <= 5);
}

/// قاعدة الاختيار بالترتيب: أول شرط يصح يُطبَّق.
SeasonalOccasion activeOccasion(SeasonalConfig cfg, DateTime now) {
  if (cfg.kill) return SeasonalOccasion.original;
  if (cfg.ramadanOn) return SeasonalOccasion.ramadan;
  final until = cfg.eidUntil;
  if (until != null && now.toUtc().isBefore(until)) {
    return SeasonalOccasion.eidFitr;
  }
  if (cfg.newYearEnabled && isNewYearPeriod(now)) {
    return SeasonalOccasion.newYear;
  }
  return SeasonalOccasion.original;
}

/// أقرب لحظة قادمة قد تتغير فيها الأيقونة بلا ضغطة من المالك:
/// نهاية العيد، أو بداية رأس السنة (25/12) أو نهايته (6/1)، بتوقيت بغداد.
DateTime nextSeasonalBoundary(SeasonalConfig cfg, DateTime now) {
  final n = now.toUtc();
  final b = _baghdadWall(n);
  final candidates = <DateTime>[
    _baghdadMidnight(b.year, 12, 25),
    _baghdadMidnight(b.year + 1, 12, 25),
    _baghdadMidnight(b.year, 1, 6),
    _baghdadMidnight(b.year + 1, 1, 6),
    if (cfg.eidUntil != null) cfg.eidUntil!,
  ].where((t) => t.isAfter(n)).toList()
    ..sort();
  return candidates.first;
}

/// معرّف موسم المناسبة الحالية، حتى تظهر التهنئة مرة واحدة لكل موسم:
/// - رأس السنة: سنة يوم 25/12 (فـ 3/1/2028 من موسم 2027).
/// - رمضان: لحظة تشغيله.
/// - العيد: موعد نهايته.
/// `null` للأيقونة الأصلية.
String? seasonIdFor(SeasonalOccasion o, SeasonalConfig cfg, DateTime now) {
  switch (o) {
    case SeasonalOccasion.original:
      return null;
    case SeasonalOccasion.newYear:
      final b = _baghdadWall(now);
      return 'new_year:${b.month == 1 ? b.year - 1 : b.year}';
    case SeasonalOccasion.ramadan:
      final at = cfg.ramadanChangedAt;
      return 'ramadan:${at?.toIso8601String() ?? _baghdadWall(now).year}';
    case SeasonalOccasion.eidFitr:
      return 'eid_fitr:${cfg.eidUntil?.toIso8601String() ?? _baghdadWall(now).year}';
  }
}
