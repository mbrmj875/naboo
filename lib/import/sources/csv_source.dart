import 'dart:convert';
import 'dart:typed_data';

import '../raw_table.dart';

/// قارئ CSV ونص ملصوق (مفصول بفاصلة أو فاصلة منقوطة أو Tab).
///
/// يدعم الحقول بين علامتي تنصيص وأسطراً داخلها. الترميز UTF-8 فقط: ملف
/// بترميز ويندوز العربي القديم يُرفض برسالة واضحة بدل حروف مشوّهة.
class CsvSource {
  CsvSource._();

  static RawTable fromBytes(Uint8List bytes, {String name = 'CSV'}) {
    var start = 0;
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      start = 3;
    }
    if (bytes.length >= 2 &&
        ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
            (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
      return fromText(_decodeUtf16(bytes), name: name);
    }
    final String text;
    try {
      text = utf8.decode(bytes.sublist(start));
    } on FormatException {
      throw const ImportFileException(
        'csv_not_utf8',
        'ترميز الملف قديم (ليس UTF-8) فتظهر الحروف العربية مشوّهة. '
            'افتحه في Excel واحفظه باسم «CSV UTF-8»، أو احفظه ملف Excel (.xlsx).',
      );
    }
    return fromText(text, name: name);
  }

  static String _decodeUtf16(Uint8List b) {
    final little = b[0] == 0xFF;
    final units = <int>[];
    for (var i = 2; i + 1 < b.length; i += 2) {
      units.add(little ? b[i] | (b[i + 1] << 8) : (b[i] << 8) | b[i + 1]);
    }
    return String.fromCharCodes(units);
  }

  /// نص ملصوق من Excel يأتي مفصولاً بـ Tab؛ الملف عادة بفاصلة.
  static RawTable fromText(String text, {String name = 'CSV'}) {
    final sep = _detectSeparator(text);
    return RawTable.fromGrid(name, parse(text, sep));
  }

  static String _detectSeparator(String text) {
    final firstLines = text.split(RegExp(r'\r\n|\n|\r')).take(5).join('\n');
    var best = ',';
    var bestCount = -1;
    for (final s in const ['\t', ',', ';', '|']) {
      final n = s.allMatches(firstLines).length;
      if (n > bestCount) {
        best = s;
        bestCount = n;
      }
    }
    return best;
  }

  static List<List<String?>> parse(String text, String sep) {
    final rows = <List<String?>>[];
    var row = <String?>[];
    final field = StringBuffer();
    var inQuotes = false;
    var fieldStarted = false;
    final sepCode = sep.codeUnitAt(0);

    void endField() {
      final v = field.toString();
      row.add(v.isEmpty && !fieldStarted ? null : v);
      field.clear();
      fieldStarted = false;
    }

    void endRow() {
      endField();
      rows.add(row);
      row = <String?>[];
    }

    final units = text.codeUnits;
    for (var i = 0; i < units.length; i++) {
      final c = units[i];
      if (inQuotes) {
        if (c == 0x22) {
          if (i + 1 < units.length && units[i + 1] == 0x22) {
            field.writeCharCode(0x22);
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.writeCharCode(c);
        }
        continue;
      }
      if (c == 0x22 && field.isEmpty) {
        inQuotes = true;
        fieldStarted = true;
      } else if (c == sepCode) {
        endField();
      } else if (c == 0x0D) {
        if (i + 1 < units.length && units[i + 1] == 0x0A) i++;
        endRow();
      } else if (c == 0x0A) {
        endRow();
      } else {
        field.writeCharCode(c);
      }
    }
    if (field.isNotEmpty || row.isNotEmpty || fieldStarted) endRow();
    return rows;
  }
}
