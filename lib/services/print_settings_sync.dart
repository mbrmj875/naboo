import 'dart:convert';

/// دمج صف [print_settings] الوارد من جهاز آخر (سجل التعديلات أو النسخة الكاملة).
///
/// * صف فارغ (بلا اسم ولا عنوان ولا شعار ولا هاتف) لا يمسح محلاً معبأ.
/// * صف معبأ يحل محل صف فارغ هنا مهما كان وقته (إعادة تثبيت أحدث زمناً).
/// * الطابعة وحجم الورق خاصة بالجهاز: تبقى قيمه هو في الصف الذي يُكتب.
class PrintSettingsSync {
  PrintSettingsSync._();

  /// مفاتيح داخل `payload` تتبع الطابعة الموصولة بهذا الجهاز.
  static const deviceKeys = <String>{
    'paperFormat',
    'thermalEscPosEnabled',
    'thermalLanHost',
    'thermalLanPort',
    'thermalLanTimeoutMs',
  };

  static Map<String, dynamic>? _payload(Map<String, dynamic> row) {
    final raw = (row['payload'] ?? '').toString();
    if (raw.trim().isEmpty) return null;
    try {
      final m = jsonDecode(raw);
      return m is Map ? Map<String, dynamic>.from(m) : null;
    } catch (_) {
      return null;
    }
  }

  /// هل الصف بلا هوية محل مفيدة؟
  static bool isBlank(Map<String, dynamic> row) {
    final m = _payload(row);
    if (m == null) return true;
    String t(String k) => (m[k] ?? '').toString().trim();
    final phones = m['storePhones'];
    final hasPhone =
        phones is List && phones.any((p) => p.toString().trim().isNotEmpty);
    return t('storeTitleLine').isEmpty &&
        t('storeAddress').isEmpty &&
        t('storeLogoBase64').isEmpty &&
        !hasPhone;
  }

  /// ما يُفعل بالصف الوارد أمام الصف المحلي.
  static PrintSettingsDecision decide(
    Map<String, dynamic> local,
    Map<String, dynamic> incoming,
  ) {
    final localBlank = isBlank(local);
    final incomingBlank = isBlank(incoming);
    if (!localBlank && incomingBlank) return PrintSettingsDecision.keepLocal;
    if (localBlank && !incomingBlank) return PrintSettingsDecision.takeIncoming;
    return PrintSettingsDecision.byTime;
  }

  /// [incoming] بعد إبقاء قيم الطابعة المحلية في `payload`. صف محلي بلا
  /// payload مقروء: الوارد كما هو.
  static Map<String, dynamic> keepDeviceFields(
    Map<String, dynamic> local,
    Map<String, dynamic> incoming,
  ) {
    final mine = _payload(local);
    final theirs = _payload(incoming);
    if (mine == null || theirs == null) return incoming;
    for (final k in deviceKeys) {
      if (mine.containsKey(k)) {
        theirs[k] = mine[k];
      } else {
        theirs.remove(k);
      }
    }
    return Map<String, dynamic>.from(incoming)..['payload'] = jsonEncode(theirs);
  }
}

enum PrintSettingsDecision { keepLocal, takeIncoming, byTime }
