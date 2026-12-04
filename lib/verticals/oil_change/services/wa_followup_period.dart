/// مدة التذكير بعد الغيار، واختيار الموظف لسيارة واحدة من البطاقة.
///
/// docs/specs/whatsapp_messages_hub_plan_ar.md §5: الاختيار يُحفظ للسيارة (اللوحة) على
/// السيرفر ويُستعمل تلقائياً في زياراتها القادمة. التواريخ المعروضة تأتي من السيرفر
/// (نفس دالة الحجز) ولا تُحسب في التطبيق.
library;

class WaFollowupPeriod {
  const WaFollowupPeriod(this.value, this.unit);

  final int value;

  /// day | week | month (قاعدة المحل قد تكون hour أو year أيضاً).
  final String unit;

  static WaFollowupPeriod? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final v = int.tryParse('${raw['value']}');
    final u = raw['unit']?.toString();
    if (v == null || v < 1 || u == null || u.isEmpty) return null;
    return WaFollowupPeriod(v, u);
  }

  /// نفس حدود السيرفر (wa_followup_valid_delay).
  static int maxFor(String unit) => switch (unit) {
    'day' => 730,
    'week' => 104,
    'month' => 24,
    _ => 0,
  };

  bool get isValidForCar => value >= 1 && value <= maxFor(unit);

  /// «3 أشهر»، «أسبوعان»، «10 أيام»…
  String get label => waFollowupPeriodLabel(value, unit);

  @override
  bool operator ==(Object other) =>
      other is WaFollowupPeriod && other.value == value && other.unit == unit;

  @override
  int get hashCode => Object.hash(value, unit);
}

enum WaFollowupChoiceMode {
  /// مدة المحل العامة.
  shopDefault,

  /// مدة خاصة لهذه السيارة.
  custom,

  /// بلا تذكير لهذه السيارة.
  off,
}

class WaFollowupChoice {
  const WaFollowupChoice._(this.mode, this.period);

  static const shopDefault = WaFollowupChoice._(
    WaFollowupChoiceMode.shopDefault,
    null,
  );
  static const off = WaFollowupChoice._(WaFollowupChoiceMode.off, null);

  factory WaFollowupChoice.custom(WaFollowupPeriod period) =>
      WaFollowupChoice._(WaFollowupChoiceMode.custom, period);

  final WaFollowupChoiceMode mode;
  final WaFollowupPeriod? period;

  /// ما يُرسل للسيرفر في p_override.
  Map<String, dynamic> toJson() => switch (mode) {
    WaFollowupChoiceMode.shopDefault => {'mode': 'default'},
    WaFollowupChoiceMode.off => {'mode': 'off'},
    WaFollowupChoiceMode.custom => {
      'mode': 'custom',
      'value': period!.value,
      'unit': period!.unit,
    },
  };

  static WaFollowupChoice? fromJson(Object? raw) {
    if (raw is! Map) return null;
    switch (raw['mode']) {
      case 'default':
        return shopDefault;
      case 'off':
        return off;
      case 'custom':
        final p = WaFollowupPeriod.fromJson(raw);
        return p == null ? null : WaFollowupChoice.custom(p);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is WaFollowupChoice && other.mode == mode && other.period == period;

  @override
  int get hashCode => Object.hash(mode, period);
}

/// ما يحتاجه سطر التذكير في البطاقة (من wa_followup_card_info).
class WaFollowupCardInfo {
  const WaFollowupCardInfo({
    required this.enabled,
    this.rule,
    this.ruleDue,
    this.saved,
    this.savedDue,
    this.optedOut = false,
  });

  /// التذكير مفعّل في المحل.
  final bool enabled;
  final WaFollowupPeriod? rule;

  /// موعد التذكير بمدة المحل لو حُفظت البطاقة الآن.
  final DateTime? ruleDue;

  /// المحفوظ لهذه السيارة من زيارة سابقة (custom أو off)، أو null.
  final WaFollowupChoice? saved;
  final DateTime? savedDue;

  /// الزبون طلب الإيقاف بنفسه (رد «إيقاف»).
  final bool optedOut;

  factory WaFollowupCardInfo.fromJson(Map<String, dynamic> j) {
    final ov = j['override'];
    WaFollowupChoice? saved;
    if (ov is Map) {
      saved = ov['mode'] == 'off'
          ? WaFollowupChoice.off
          : WaFollowupChoice.fromJson({...ov, 'mode': 'custom'});
    }
    return WaFollowupCardInfo(
      enabled: j['enabled'] == true,
      rule: WaFollowupPeriod.fromJson(j['rule']),
      ruleDue: _date(j['rule_due']),
      saved: saved,
      savedDue: _date(j['override_due']),
      optedOut: j['opted_out'] == true,
    );
  }

  static DateTime? _date(Object? raw) =>
      raw == null ? null : DateTime.tryParse(raw.toString())?.toLocal();
}

/// اختيار الموظف في النافذة مع تاريخه المحسوب من السيرفر.
class WaReminderPick {
  const WaReminderPick(this.choice, this.due);

  final WaFollowupChoice choice;

  /// null عند «بلا تذكير» أو إن تعذر حسابه (بلا شبكة).
  final DateTime? due;
}

String waFollowupPeriodLabel(int n, String unit) {
  String pick(String one, String two, String few, String many) {
    if (n == 1) return one;
    if (n == 2) return two;
    if (n >= 3 && n <= 10) return '$n $few';
    return '$n $many';
  }

  return switch (unit) {
    'hour' => pick('ساعة', 'ساعتان', 'ساعات', 'ساعة'),
    'day' => pick('يوم واحد', 'يومان', 'أيام', 'يوماً'),
    'week' => pick('أسبوع', 'أسبوعان', 'أسابيع', 'أسبوعاً'),
    'year' => pick('سنة', 'سنتان', 'سنوات', 'سنة'),
    _ => pick('شهر', 'شهران', 'أشهر', 'شهراً'),
  };
}

const _iraqMonths = [
  'كانون الثاني',
  'شباط',
  'آذار',
  'نيسان',
  'أيار',
  'حزيران',
  'تموز',
  'آب',
  'أيلول',
  'تشرين الأول',
  'تشرين الثاني',
  'كانون الأول',
];

const _weekdays = [
  'الاثنين',
  'الثلاثاء',
  'الأربعاء',
  'الخميس',
  'الجمعة',
  'السبت',
  'الأحد',
];

/// «الأحد 18 كانون الثاني 2027، 8:00 صباحاً» بتوقيت الجهاز.
String waFollowupDueLabel(DateTime due, {bool withTime = true}) {
  final d = due.toLocal();
  final date =
      '${_weekdays[d.weekday - 1]} ${d.day} ${_iraqMonths[d.month - 1]} ${d.year}';
  if (!withTime) return date;
  final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final mm = d.minute.toString().padLeft(2, '0');
  final part = d.hour < 12 ? 'صباحاً' : 'مساءً';
  return '$date، $h12:$mm $part';
}
