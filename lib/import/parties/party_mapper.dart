// خطة الاستيراد، المرحلة 3: ربط أعمدة ملف الزبائن/الموردين/السيارات بالحقول.

import '../../utils/arabic_search_match.dart';
import '../column_mapper.dart';
import '../normalizers/numbers.dart';
import '../raw_table.dart';
import 'party_schema.dart';

class PartyMapping {
  PartyMapping(this.kind, Map<PartyField, ColumnMatch> fields)
    : fields = Map.unmodifiable(fields);

  final PartyKind kind;
  final Map<PartyField, ColumnMatch> fields;

  int? columnOf(PartyField f) => fields[f]?.column;

  List<PartyField> get missingRequired => [
    for (final f in kind.fields)
      if (kind.isRequired(f) && !fields.containsKey(f)) f,
  ];

  PartyMapping withField(PartyField f, int? column) {
    final next = Map<PartyField, ColumnMatch>.from(fields)..remove(f);
    if (column != null) {
      next.removeWhere((_, m) => m.column == column);
      next[f] = ColumnMatch(column, 1, 'اختيارك');
    }
    return PartyMapping(kind, next);
  }

  /// يضع اقتراحاً (من المساعد) لحقل، فيُزال من أي حقل آخر كان على العمود.
  PartyMapping withMatch(PartyField f, ColumnMatch m) {
    final next = Map<PartyField, ColumnMatch>.from(fields)..remove(f);
    next.removeWhere((_, x) => x.column == m.column);
    next[f] = m;
    return PartyMapping(kind, next);
  }

  Map<String, int> toJson() => {
    for (final e in fields.entries) e.key.name: e.value.column,
  };

  static PartyMapping fromJson(
    PartyKind kind,
    Map<String, Object?> j,
    int columnCount,
  ) {
    final out = <PartyField, ColumnMatch>{};
    for (final f in kind.fields) {
      final c = j[f.name];
      if (c is int && c >= 0 && c < columnCount) {
        out[f] = ColumnMatch(c, 1, 'قالب محفوظ');
      }
    }
    return PartyMapping(kind, out);
  }
}

class PartyMapper {
  PartyMapper._();

  /// بصمة القالب: النوع ثم العناوين، فلا يختلط قالب الزبائن بقالب المواد.
  static String signature(PartyKind kind, RawTable t) =>
      '${kind.entity}#${ColumnMapper.headerSignature(t)}';

  static PartyMapping suggest(PartyKind kind, RawTable t) {
    final headers = [for (final h in t.headers) normalizeArabicSearchText(h)];
    final allowed = kind.fields.toSet();
    final candidates = <({PartyField f, int col, double score, String why})>[];
    for (final e in partyKeywords.entries) {
      if (!allowed.contains(e.key)) continue;
      for (var c = 0; c < headers.length; c++) {
        var s = ColumnMapper.headerScore(headers[c], e.value);
        if (s <= 0) continue;
        // «هاتف 2» يذهب للهاتف الثاني لا الأول.
        if (e.key == PartyField.phone && RegExp(r'[2٢]').hasMatch(headers[c])) {
          s *= 0.5;
        }
        candidates.add((
          f: e.key,
          col: c,
          score: s,
          why: s >= 0.95
              ? 'العنوان «${t.headers[c]}»'
              : 'العنوان يشبه «${t.headers[c]}»',
        ));
      }
    }
    candidates.sort((a, b) => b.score.compareTo(a.score));
    final fields = <PartyField, ColumnMatch>{};
    final used = <int>{};
    for (final c in candidates) {
      if (fields.containsKey(c.f) || used.contains(c.col)) continue;
      fields[c.f] = ColumnMatch(c.col, c.score, c.why);
      used.add(c.col);
    }
    // بلا عنوان مفهوم: الهاتف من شكل القيم، والاسم من النصوص.
    if (allowed.contains(PartyField.phone) &&
        !fields.containsKey(PartyField.phone)) {
      final c = _bestColumn(t, used, _looksLikePhone);
      if (c != null) {
        fields[PartyField.phone] = ColumnMatch(c, 0.5, 'قيمه أرقام هواتف');
        used.add(c);
      }
    }
    final nameField = kind == PartyKind.vehicle
        ? PartyField.plate
        : PartyField.name;
    if (!fields.containsKey(nameField) && kind != PartyKind.vehicle) {
      final c = _bestColumn(t, used, _looksLikeName);
      if (c != null) {
        fields[nameField] = ColumnMatch(c, 0.5, 'قيمه نصوص مثل الأسماء');
        used.add(c);
      }
    }
    return PartyMapping(kind, fields);
  }

  static bool _looksLikePhone(String v) {
    final d = v.replaceAll(RegExp(r'[\s\-+()]'), '');
    final folded = d.replaceAllMapped(
      RegExp('[٠-٩]'),
      (m) => '${m[0]!.codeUnitAt(0) - 0x0660}',
    );
    return RegExp(r'^(00964|964|0)?7\d{9}$').hasMatch(folded);
  }

  static bool _looksLikeName(String v) =>
      RegExp(r'[ء-يa-zA-Z]{2,}').hasMatch(v) &&
      parseImportNumber(v).value == null;

  static int? _bestColumn(
    RawTable t,
    Set<int> used,
    bool Function(String) test,
  ) {
    final sample = t.rows.take(50).toList();
    int? best;
    var bestRatio = 0.0;
    for (var c = 0; c < t.columnCount; c++) {
      if (used.contains(c)) continue;
      var filled = 0;
      var hits = 0;
      for (final r in sample) {
        final v = r.cell(c)?.trim() ?? '';
        if (v.isEmpty) continue;
        filled++;
        if (test(v)) hits++;
      }
      if (filled < 3) continue;
      final ratio = hits / filled;
      if (ratio >= 0.8 && ratio > bestRatio) {
        best = c;
        bestRatio = ratio;
      }
    }
    return best;
  }
}
