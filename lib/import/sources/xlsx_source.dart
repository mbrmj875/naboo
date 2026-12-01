import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../raw_table.dart';

/// قارئ ملفات Excel الحديثة (.xlsx): كل ورقة جدول خام.
///
/// يقرأ القيم المخزنة كما هي (لا يعيد حساب المعادلات): الخلية المحسوبة
/// تحمل آخر نتيجة حفظها Excel. الخلية التي فيها خطأ (#N/A…) تُقرأ فارغة.
class XlsxSource {
  XlsxSource._();

  /// حد أعلى يحمي الهاتف من ملف غير معقول.
  static const maxRows = 100000;

  static List<RawTable> fromBytes(Uint8List bytes) {
    final Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const ImportFileException(
        'xlsx_broken',
        'تعذر فتح ملف Excel. قد يكون تالفاً أو محمياً بكلمة سر.',
      );
    }
    final workbook = _xml(zip, 'xl/workbook.xml');
    if (workbook == null) {
      throw const ImportFileException(
        'xlsx_no_workbook',
        'الملف ليس ملف Excel صالحاً (.xlsx).',
      );
    }
    final rels = _relationships(zip);
    final shared = _sharedStrings(zip);

    final tables = <RawTable>[];
    for (final sheet in workbook.findAllElements('sheet')) {
      final name = sheet.getAttribute('name') ?? 'ورقة ${tables.length + 1}';
      final rid =
          sheet.getAttribute('r:id') ??
          sheet.attributes
              .where((a) => a.name.local == 'id')
              .map((a) => a.value)
              .firstOrNull;
      final target = rid == null ? null : rels[rid];
      if (target == null) continue;
      final doc = _xml(zip, target);
      if (doc == null) continue;
      tables.add(RawTable.fromGrid(name, _grid(doc, shared)));
    }
    if (tables.isEmpty) {
      throw const ImportFileException(
        'xlsx_no_sheets',
        'لم أجد أي ورقة فيها بيانات داخل ملف Excel.',
      );
    }
    return tables;
  }

  static XmlDocument? _xml(Archive zip, String path) {
    final f = zip.findFile(path);
    if (f == null) return null;
    try {
      return XmlDocument.parse(utf8.decode(f.content, allowMalformed: true));
    } catch (_) {
      return null;
    }
  }

  /// rId → مسار الورقة داخل الملف.
  static Map<String, String> _relationships(Archive zip) {
    final doc = _xml(zip, 'xl/_rels/workbook.xml.rels');
    final out = <String, String>{};
    if (doc == null) return out;
    for (final r in doc.findAllElements('Relationship')) {
      final id = r.getAttribute('Id');
      var target = r.getAttribute('Target');
      if (id == null || target == null) continue;
      if (target.startsWith('/')) {
        target = target.substring(1);
      } else if (!target.startsWith('xl/')) {
        target = 'xl/$target';
      }
      out[id] = target;
    }
    return out;
  }

  static List<String> _sharedStrings(Archive zip) {
    final doc = _xml(zip, 'xl/sharedStrings.xml');
    if (doc == null) return const [];
    return [for (final si in doc.findAllElements('si')) _textOf(si)];
  }

  /// نص الخلية: كل عناصر `t` ما عدا النطق الياباني (`rPh`).
  static String _textOf(XmlElement e) {
    final b = StringBuffer();
    for (final t in e.findAllElements('t')) {
      final parent = t.parentElement;
      if (parent != null && parent.name.local == 'rPh') continue;
      b.write(t.innerText);
    }
    return b.toString();
  }

  static List<List<String?>> _grid(XmlDocument doc, List<String> shared) {
    final grid = <List<String?>>[];
    var nextRow = 1;
    for (final row in doc.findAllElements('row')) {
      final r = int.tryParse(row.getAttribute('r') ?? '') ?? nextRow;
      nextRow = r + 1;
      if (r > maxRows + 1) {
        throw const ImportFileException(
          'xlsx_too_big',
          'الملف أكبر من 100,000 سطر. قسّمه إلى ملفات أصغر.',
        );
      }
      while (grid.length < r) {
        grid.add(<String?>[]);
      }
      final cells = grid[r - 1];
      var nextCol = 0;
      for (final c in row.findElements('c')) {
        final col = _colIndex(c.getAttribute('r')) ?? nextCol;
        nextCol = col + 1;
        final value = _cellValue(c, shared);
        while (cells.length <= col) {
          cells.add(null);
        }
        cells[col] = value;
      }
    }
    return grid;
  }

  static String? _cellValue(XmlElement c, List<String> shared) {
    final type = c.getAttribute('t');
    if (type == 'inlineStr') {
      final isEl = c.getElement('is');
      return isEl == null ? null : _textOf(isEl);
    }
    final v = c.getElement('v')?.innerText;
    if (v == null) return null;
    switch (type) {
      case 's':
        final i = int.tryParse(v);
        return i != null && i >= 0 && i < shared.length ? shared[i] : null;
      case 'b':
        return v == '1' ? 'نعم' : 'لا';
      case 'e':
        return null;
      default:
        return v;
    }
  }

  /// «AB12» → 27 (العمود يبدأ من 0).
  static int? _colIndex(String? ref) {
    if (ref == null || ref.isEmpty) return null;
    var n = 0;
    var any = false;
    for (final u in ref.toUpperCase().codeUnits) {
      if (u < 0x41 || u > 0x5A) break;
      n = n * 26 + (u - 0x40);
      any = true;
    }
    return any ? n - 1 : null;
  }
}
