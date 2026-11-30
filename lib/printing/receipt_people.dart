import 'package:flutter/foundation.dart';

import '../services/database_helper.dart';
import '../utils/app_logger.dart';
import 'receipt_model.dart';

/// اسم الشخص الحقيقي في الإيصال بدل اسم الدخول.
///
/// الفواتير تحفظ اسم دخول من أنشأها (`createdByUserName`)، وهو للمالك بريد
/// Gmail الذي سجّل به، وللموظف اسم مولَّد مثل `ahmed_1234`. هذا الحقل تبقى
/// عليه التقارير (فلتر الموظف)، فلا يُغيَّر في الحفظ؛ يُترجَم هنا عند الطباعة
/// إلى «الاسم الظاهر» من جدول المستخدمين.
abstract final class ReceiptPeople {
  /// مفتاح المالك في خريطة الأسماء: اسم الدخول ← هذا يعني «المالك».
  static const ownerMark = '\u0000owner';

  /// اسم الدخول أو البريد (بحروف صغيرة) ← الاسم الظاهر، وللمالك [ownerMark]
  /// ملحقاً بالاسم. قابل للاستبدال في الاختبارات.
  @visibleForTesting
  static Future<Map<String, String>> Function() loadNames = _loadFromDb;

  static Map<String, String>? _cache;
  static DateTime? _cacheAt;
  static const _ttl = Duration(minutes: 2);

  @visibleForTesting
  static void clearCache() {
    _cache = null;
    _cacheAt = null;
  }

  static bool looksLikeEmail(String s) => s.contains('@');

  /// الاسم المطبوع لاسم دخول [raw]. فارغ إن لم يُعرف اسم حقيقي لبريد،
  /// حتى لا يُطبع البريد على ورقة الزبون.
  static Future<String> nameFor(String? raw, {String ownerName = ''}) async {
    final t = (raw ?? '').trim();
    if (t.isEmpty) return '';
    Map<String, String> names;
    try {
      names = await _names();
    } catch (e, st) {
      AppLogger.error('ReceiptPeople', 'loadNames', e, st);
      names = const {};
    }
    return pick(t, names, ownerName: ownerName);
  }

  /// منطق الاختيار بلا قاعدة بيانات.
  @visibleForTesting
  static String pick(
    String raw,
    Map<String, String> names, {
    String ownerName = '',
  }) {
    final t = raw.trim();
    var hit = names[t.toLowerCase()] ?? '';
    if (hit.endsWith(ownerMark)) {
      // المالك: الاسم الذي كتبه في «معلومات المحل» أولاً، ثم اسم حسابه.
      if (ownerName.trim().isNotEmpty) return ownerName.trim();
      hit = hit.substring(0, hit.length - ownerMark.length);
    }
    hit = hit.trim();
    if (hit.isNotEmpty && !looksLikeEmail(hit)) return hit;
    if (looksLikeEmail(t)) return '';
    return t;
  }

  /// يستبدل أسماء قسم الكاشير (الكاشير، المنفّذ، المستلم، الموظف).
  static Future<ReceiptDocument> resolve(
    ReceiptDocument doc, {
    String ownerName = '',
  }) async {
    final idx = <int>[
      for (var i = 0; i < doc.fields.length; i++)
        if (doc.fields[i].section == ReceiptSection.cashier) i,
    ];
    if (idx.isEmpty) return doc;
    final fields = [...doc.fields];
    var changed = false;
    for (final i in idx.reversed) {
      final f = fields[i];
      final name = await nameFor(f.value, ownerName: ownerName);
      if (name == f.value) continue;
      changed = true;
      if (name.isEmpty) {
        fields.removeAt(i);
      } else {
        fields[i] = ReceiptField(f.label, name, section: f.section, bold: f.bold);
      }
    }
    return changed ? doc.withFields(fields) : doc;
  }

  static Future<Map<String, String>> _names() async {
    final now = DateTime.now();
    final c = _cache;
    if (c != null && _cacheAt != null && now.difference(_cacheAt!) < _ttl) {
      return c;
    }
    final m = await loadNames();
    _cache = m;
    _cacheAt = now;
    return m;
  }

  static Future<Map<String, String>> _loadFromDb() async {
    final db = await DatabaseHelper().database;
    final rows = await db.query(
      'users',
      columns: ['username', 'email', 'displayName', 'role'],
    );
    final out = <String, String>{};
    for (final r in rows) {
      var name = (r['displayName'] ?? '').toString().trim();
      final owner = (r['role'] ?? '').toString() == 'owner';
      if (name.isEmpty && !owner) continue;
      if (owner) name = '$name$ownerMark';
      for (final k in [r['username'], r['email']]) {
        final key = (k ?? '').toString().trim().toLowerCase();
        if (key.isNotEmpty) out.putIfAbsent(key, () => name);
      }
    }
    return out;
  }
}
