import 'dart:typed_data';

import '../raw_table.dart';
import 'text_decode.dart';

/// قارئ CSV ونص ملصوق (مفصول بفاصلة أو فاصلة منقوطة أو Tab).
///
/// يدعم الحقول بين علامتي تنصيص وأسطراً داخلها. الترميز UTF-8 أو UTF-16،
/// وإلا ترميز ويندوز العربي القديم (1256).
class CsvSource {
  CsvSource._();

  static RawTable fromBytes(Uint8List bytes, {String name = 'CSV'}) =>
      fromText(ImportTextDecode.decode(bytes), name: name);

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
