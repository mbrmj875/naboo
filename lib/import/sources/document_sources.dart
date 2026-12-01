// قارئات «افتح أي ملف»: Word (.docx)، LibreOffice (.ods)، صفحات الويب
// وملفات «xls» التي هي HTML، جداول XML (ومنها Excel 2003)، JSON، وجهات
// الاتصال (.vcf). كلها تعيد جداول خاماً تمر بالمعاينة نفسها.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../raw_table.dart';
import 'csv_source.dart';
import 'text_decode.dart';

abstract final class DocumentSources {
  // ───────────── Word ─────────────

  /// كل جدول في المستند ورقة. بلا جداول: الفقرات نص (سطر لكل فقرة)، فإن
  /// كانت مفصولة بـ Tab أو فواصل صارت جدولاً، وإلا عموداً واحداً.
  static List<RawTable> docx(Archive zip) {
    final doc = _xml(zip, 'word/document.xml');
    if (doc == null) {
      throw const ImportFileException('docx_broken', 'تعذر فتح ملف Word.');
    }
    final tables = <RawTable>[];
    for (final tbl in doc.findAllElements('w:tbl')) {
      // الجداول المتداخلة تُقرأ مع الجدول الذي يحتويها.
      if (tbl.ancestors.whereType<XmlElement>().any(
        (a) => a.name.qualified == 'w:tbl',
      )) {
        continue;
      }
      final grid = <List<String?>>[
        for (final tr in tbl.findElements('w:tr'))
          [
            for (final tc in tr.findElements('w:tc'))
              for (var i = 0; i < _span(tc); i++)
                i == 0 ? _nullIfEmpty(_wText(tc)) : null,
          ],
      ];
      final t = RawTable.fromGrid('جدول ${tables.length + 1}', grid);
      if (t.headers.isNotEmpty) tables.add(t);
    }
    if (tables.isNotEmpty) return tables;
    final body = doc.findAllElements('w:body').firstOrNull;
    final lines = [
      for (final p in (body ?? doc.rootElement).findAllElements('w:p'))
        _wText(p),
    ].where((l) => l.trim().isNotEmpty).join('\n');
    return [textTable(lines, 'نص المستند')];
  }

  static String? _nullIfEmpty(String s) => s.isEmpty ? null : s;

  static int _span(XmlElement tc) {
    final v = tc
        .findAllElements('w:gridSpan')
        .firstOrNull
        ?.getAttribute('w:val');
    final n = int.tryParse(v ?? '') ?? 1;
    return n.clamp(1, 50);
  }

  static String _wText(XmlElement e) {
    final paras = e.name.qualified == 'w:p' ? [e] : e.findAllElements('w:p');
    return [
      for (final p in paras)
        [
          for (final n in p.descendants.whereType<XmlElement>())
            if (n.name.qualified == 'w:t')
              n.innerText
            else if (n.name.qualified == 'w:tab')
              '\t',
        ].join(),
    ].where((s) => s.isNotEmpty).join(' ').trim();
  }

  // ───────────── LibreOffice ─────────────

  static List<RawTable> ods(Archive zip) {
    final doc = _xml(zip, 'content.xml');
    if (doc == null) {
      throw const ImportFileException(
        'ods_broken',
        'تعذر فتح ملف LibreOffice.',
      );
    }
    final tables = <RawTable>[];
    for (final t in doc.findAllElements('table:table')) {
      final grid = <List<String?>>[];
      for (final row in t.findAllElements('table:table-row')) {
        final cells = <String?>[];
        for (final c in row.childElements) {
          final q = c.name.qualified;
          if (q != 'table:table-cell' && q != 'table:covered-table-cell') {
            continue;
          }
          final v = _odsValue(c);
          final rep =
              int.tryParse(
                c.getAttribute('table:number-columns-repeated') ?? '',
              ) ??
              1;
          // الخلايا الفارغة المكررة حتى آخر الورقة لا تُبنى.
          final n = v == null ? rep.clamp(1, 64) : rep.clamp(1, 1024);
          for (var i = 0; i < n; i++) {
            cells.add(v);
          }
        }
        final rep =
            int.tryParse(
              row.getAttribute('table:number-rows-repeated') ?? '',
            ) ??
            1;
        final blank = cells.every((x) => x == null);
        final n = blank ? 1 : rep.clamp(1, 1024);
        for (var i = 0; i < n; i++) {
          grid.add(List<String?>.of(cells));
        }
      }
      final name = t.getAttribute('table:name') ?? 'ورقة ${tables.length + 1}';
      tables.add(RawTable.fromGrid(name, grid));
    }
    if (tables.isEmpty) {
      throw const ImportFileException(
        'ods_no_sheets',
        'لم أجد أي ورقة فيها بيانات داخل الملف.',
      );
    }
    return tables;
  }

  static String? _odsValue(XmlElement c) {
    final type = c.getAttribute('office:value-type');
    switch (type) {
      case 'float' || 'currency' || 'percentage':
        final v = c.getAttribute('office:value');
        if (v != null) return v;
      case 'date':
        final v = c.getAttribute('office:date-value');
        if (v != null) return v.length >= 10 ? v.substring(0, 10) : v;
      case 'boolean':
        return c.getAttribute('office:boolean-value') == 'true' ? 'نعم' : 'لا';
    }
    final text = [
      for (final p in c.findElements('text:p')) p.innerText,
    ].join(' ').trim();
    return text.isEmpty ? null : text;
  }

  // ───────────── صفحات الويب ─────────────

  static bool looksHtml(String text) {
    final head = text.length > 4096 ? text.substring(0, 4096) : text;
    return RegExp(
      r'<(html|table|body|!doctype html)',
      caseSensitive: false,
    ).hasMatch(head);
  }

  /// كل `<table>` ورقة (برامج كثيرة تصدّر «xls» وهو صفحة HTML).
  static List<RawTable> html(String text) {
    final tables = <RawTable>[];
    final tableRe = RegExp(
      r'<table\b[^>]*>(.*?)</table>',
      caseSensitive: false,
      dotAll: true,
    );
    final rowRe = RegExp(
      r'<tr\b[^>]*>(.*?)(?=<tr\b|</table>|$)',
      caseSensitive: false,
      dotAll: true,
    );
    final cellRe = RegExp(
      r'<t([dh])\b([^>]*)>(.*?)(?=<t[dh]\b|</tr>|$)',
      caseSensitive: false,
      dotAll: true,
    );
    for (final tm in tableRe.allMatches(text)) {
      final grid = <List<String?>>[];
      for (final rm in rowRe.allMatches(tm.group(1)!)) {
        final cells = <String?>[];
        for (final cm in cellRe.allMatches(rm.group(1)!)) {
          final span =
              int.tryParse(
                RegExp(
                      r'colspan\s*=\s*"?(\d+)',
                      caseSensitive: false,
                    ).firstMatch(cm.group(2)!)?.group(1) ??
                    '',
              ) ??
              1;
          final v = _htmlText(cm.group(3)!);
          cells.add(v.isEmpty ? null : v);
          for (var i = 1; i < span.clamp(1, 50); i++) {
            cells.add(null);
          }
        }
        grid.add(cells);
      }
      final t = RawTable.fromGrid('جدول ${tables.length + 1}', grid);
      if (t.headers.isNotEmpty) tables.add(t);
    }
    if (tables.isNotEmpty) return tables;
    final plain = _htmlText(
      text.replaceAll(
        RegExp(r'<(br|/p|/div|/li)\b[^>]*>', caseSensitive: false),
        '\n',
      ),
      keepLines: true,
    );
    return [textTable(plain, 'نص الصفحة')];
  }

  static String _htmlText(String s, {bool keepLines = false}) {
    var t = s
        .replaceAll(
          RegExp(
            r'<(script|style)\b.*?</\1>',
            caseSensitive: false,
            dotAll: true,
          ),
          '',
        )
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]*>'), '');
    t = decodeEntities(t);
    if (keepLines) {
      return t
          .split('\n')
          .map((l) => l.replaceAll(RegExp(r'[ \t ]+'), ' ').trim())
          .where((l) => l.isNotEmpty)
          .join('\n');
    }
    return t.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String decodeEntities(String s) =>
      s.replaceAllMapped(RegExp(r'&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z]+);'), (m) {
        final e = m.group(1)!;
        if (e.startsWith('#x') || e.startsWith('#X')) {
          final c = int.tryParse(e.substring(2), radix: 16);
          return c == null ? m.group(0)! : String.fromCharCode(c);
        }
        if (e.startsWith('#')) {
          final c = int.tryParse(e.substring(1));
          return c == null ? m.group(0)! : String.fromCharCode(c);
        }
        return switch (e.toLowerCase()) {
          'nbsp' => ' ',
          'amp' => '&',
          'lt' => '<',
          'gt' => '>',
          'quot' => '"',
          'apos' => "'",
          _ => m.group(0)!,
        };
      });

  // ───────────── XML ─────────────

  static List<RawTable> xml(String text) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(text);
    } catch (_) {
      throw const ImportFileException(
        'xml_broken',
        'ملف XML تالف أو غير مكتمل.',
      );
    }
    final ss = doc.findAllElements('Worksheet', namespace: '*');
    if (ss.isNotEmpty) return _spreadsheet2003(ss);
    return _repeatedElements(doc);
  }

  /// «جدول بيانات XML 2003» من Excel.
  static List<RawTable> _spreadsheet2003(Iterable<XmlElement> sheets) {
    final tables = <RawTable>[];
    for (final ws in sheets) {
      final grid = <List<String?>>[];
      for (final row in ws.findAllElements('Row', namespace: '*')) {
        final idx = int.tryParse(_attr(row, 'Index') ?? '');
        if (idx != null) {
          while (grid.length < idx - 1) {
            grid.add(<String?>[]);
          }
        }
        final cells = <String?>[];
        for (final c in row.findElements('Cell', namespace: '*')) {
          final ci = int.tryParse(_attr(c, 'Index') ?? '');
          if (ci != null) {
            while (cells.length < ci - 1) {
              cells.add(null);
            }
          }
          final v = c
              .findElements('Data', namespace: '*')
              .firstOrNull
              ?.innerText
              .trim();
          cells.add(v == null || v.isEmpty ? null : v);
          final across = int.tryParse(_attr(c, 'MergeAcross') ?? '') ?? 0;
          for (var i = 0; i < across.clamp(0, 50); i++) {
            cells.add(null);
          }
        }
        grid.add(cells);
      }
      tables.add(
        RawTable.fromGrid(
          _attr(ws, 'Name') ?? 'ورقة ${tables.length + 1}',
          grid,
        ),
      );
    }
    return tables;
  }

  static String? _attr(XmlElement e, String local) =>
      e.attributes.where((a) => a.name.local == local).firstOrNull?.value;

  /// عنصر يتكرر تحت أب واحد = سطر، وأبناؤه البسطاء وخصائصه = أعمدة.
  static List<RawTable> _repeatedElements(XmlDocument doc) {
    final groups = <String, List<XmlElement>>{};
    for (final e in doc.descendants.whereType<XmlElement>()) {
      final parent = e.parentElement;
      if (parent == null) continue;
      final leafKids = e.childElements.every((k) => k.childElements.isEmpty);
      if (!leafKids) continue;
      if (e.childElements.isEmpty && e.attributes.isEmpty) continue;
      groups.putIfAbsent('${parent.hashCode}/${e.name.local}', () => []).add(e);
    }
    final tables = <RawTable>[];
    for (final rows in groups.values) {
      if (rows.length < 2) continue;
      final headers = <String>[];
      for (final r in rows) {
        for (final a in r.attributes) {
          if (!headers.contains(a.name.local)) headers.add(a.name.local);
        }
        for (final k in r.childElements) {
          if (!headers.contains(k.name.local)) headers.add(k.name.local);
        }
      }
      final grid = <List<String?>>[
        headers,
        for (final r in rows)
          [
            for (final h in headers)
              () {
                final v =
                    (_attr(r, h) ??
                            r.childElements
                                .where((k) => k.name.local == h)
                                .firstOrNull
                                ?.innerText)
                        ?.trim();
                return v == null || v.isEmpty ? null : v;
              }(),
          ],
      ];
      tables.add(RawTable.fromGrid(rows.first.name.local, grid));
    }
    if (tables.isEmpty) {
      throw const ImportFileException(
        'xml_no_table',
        'ملف XML لا يحتوي قائمة بيانات (سطوراً متكررة).',
      );
    }
    return tables;
  }

  // ───────────── JSON ─────────────

  static bool looksJson(String text) {
    final t = text.trimLeft();
    return t.startsWith('{') || t.startsWith('[');
  }

  /// كل قائمة عناصرها كائنات = جدول (الحقول المتداخلة بنقطة: «price.sell»).
  static List<RawTable> json(String text) {
    Object? root;
    try {
      root = jsonDecode(text);
    } catch (_) {
      throw const ImportFileException(
        'json_broken',
        'ملف JSON تالف أو غير مكتمل.',
      );
    }
    final tables = <RawTable>[];
    void walk(Object? v, String name, int depth) {
      if (depth > 6) return;
      if (v is List) {
        final maps = v.whereType<Map>().toList();
        if (maps.isNotEmpty && maps.length * 2 >= v.length) {
          final flat = [for (final m in maps) _flatten(m)];
          final headers = <String>[];
          for (final f in flat) {
            for (final k in f.keys) {
              if (!headers.contains(k)) headers.add(k);
            }
          }
          tables.add(
            RawTable.fromGrid(name, [
              headers,
              for (final f in flat) [for (final h in headers) f[h]],
            ]),
          );
          return;
        }
        if (v.isNotEmpty && v.every((x) => x is List)) {
          tables.add(
            RawTable.fromGrid(name, [
              for (final r in v.cast<List>()) [for (final c in r) _scalar(c)],
            ]),
          );
          return;
        }
      }
      if (v is Map) {
        for (final e in v.entries) {
          walk(e.value, '${e.key}', depth + 1);
        }
      }
    }

    walk(root, 'بيانات', 0);
    if (tables.isEmpty) {
      throw const ImportFileException(
        'json_no_table',
        'ملف JSON لا يحتوي قائمة بيانات.',
      );
    }
    return tables;
  }

  static Map<String, String?> _flatten(Map m, [String prefix = '']) {
    final out = <String, String?>{};
    for (final e in m.entries) {
      final k = prefix.isEmpty ? '${e.key}' : '$prefix.${e.key}';
      final v = e.value;
      if (v is Map && prefix.split('.').length < 3) {
        out.addAll(_flatten(v, k));
      } else {
        out[k] = _scalar(v);
      }
    }
    return out;
  }

  static String? _scalar(Object? v) {
    if (v == null) return null;
    if (v is double && v == v.truncateToDouble() && v.abs() < 1e15) {
      return v.toInt().toString();
    }
    if (v is List || v is Map) return jsonEncode(v);
    final s = '$v'.trim();
    return s.isEmpty ? null : s;
  }

  // ───────────── جهات الاتصال ─────────────

  static bool looksVcard(String text) =>
      text.trimLeft().toUpperCase().startsWith('BEGIN:VCARD');

  /// جهات اتصال الهاتف ← الاسم والهاتف والهاتف 2 والعنوان والملاحظات.
  static RawTable vcard(String text) {
    // الأسطر المطوية تبدأ بمسافة، و QUOTED-PRINTABLE ينتهي سطره بـ «=».
    final unfolded = text
        .replaceAll(RegExp(r'=\r?\n'), '')
        .replaceAll(RegExp(r'\r?\n[ \t]'), '');
    final grid = <List<String?>>[
      ['الاسم', 'الهاتف', 'الهاتف 2', 'العنوان', 'ملاحظات'],
    ];
    String? fn;
    String? n;
    final tels = <String>[];
    String? adr;
    final notes = <String>[];
    for (final raw in unfolded.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      final colon = line.indexOf(':');
      if (colon < 0) continue;
      final keyPart = line.substring(0, colon);
      final params = keyPart.toUpperCase().split(';');
      final key = params.first.split('.').last;
      var value = line.substring(colon + 1);
      if (params.any((p) => p.contains('QUOTED-PRINTABLE'))) {
        value = _qp(value);
      }
      value = value.replaceAll(r'\,', ',').replaceAll(r'\;', ';').trim();
      switch (key) {
        case 'BEGIN':
          fn = null;
          n = null;
          tels.clear();
          adr = null;
          notes.clear();
        case 'FN':
          fn = value;
        case 'N':
          n = value
              .split(';')
              .where((x) => x.trim().isNotEmpty)
              .toList()
              .reversed
              .join(' ');
        case 'TEL':
          if (value.isNotEmpty) tels.add(value);
        case 'ADR':
          adr = value.split(';').where((x) => x.trim().isNotEmpty).join(' - ');
        case 'NOTE' || 'ORG':
          if (value.isNotEmpty) notes.add(value);
        case 'END':
          final name = (fn?.isNotEmpty ?? false) ? fn : n;
          if ((name?.isNotEmpty ?? false) || tels.isNotEmpty) {
            grid.add([
              name,
              tels.isNotEmpty ? tels[0] : null,
              tels.length > 1 ? tels[1] : null,
              adr,
              notes.isEmpty ? null : notes.join(' - '),
            ]);
          }
      }
    }
    return RawTable.fromGrid('جهات الاتصال', grid);
  }

  static String _qp(String s) {
    final bytes = <int>[];
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c == '=' && i + 2 < s.length) {
        final h = int.tryParse(s.substring(i + 1, i + 3), radix: 16);
        if (h != null) {
          bytes.add(h);
          i += 2;
          continue;
        }
      }
      bytes.addAll(utf8.encode(c));
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  // ───────────── نص حر ─────────────

  /// أسطر نص: إن كانت مفصولة بـ Tab أو فاصلة صارت أعمدة، وإلا عموداً واحداً
  /// عنوانه «النص» (الفهم يقول عنه: نص يحتاج قراءة).
  static RawTable textTable(String text, String name) {
    final t = CsvSource.fromText(text, name: name);
    if (t.columnCount > 1) return t;
    final lines = text
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    return RawTable(
      name: name,
      headers: const ['النص'],
      rows: [
        for (var i = 0; i < lines.length; i++) RawRow(i + 1, [lines[i]]),
      ],
    );
  }

  static XmlDocument? _xml(Archive zip, String path) {
    final f = zip.findFile(path);
    if (f == null) return null;
    try {
      return XmlDocument.parse(ImportTextDecode.decode(f.content));
    } catch (_) {
      return null;
    }
  }

  static String decodeText(Uint8List bytes) => ImportTextDecode.decode(bytes);
}
