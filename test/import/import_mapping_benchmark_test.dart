// خطة الاستيراد، المرحلة 2: قياس ربط الأعمدة على الجهاز بعينات وهمية
// (test/fixtures/import/expected.json). الشرط: ≥ 95% من الحقول صحيحة،
// ولا حقل يُربط بعمود خطأ بثقة عالية.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/column_mapper.dart';
import 'package:naboo/import/entity_schema.dart';
import 'package:naboo/import/parties/party_mapper.dart';
import 'package:naboo/import/parties/party_schema.dart';
import 'package:naboo/import/sources/import_file_reader.dart';

void main() {
  test('ربط الأعمدة على العينات ≥ 95%', () async {
    final dir = Directory('test/fixtures/import');
    final expected =
        jsonDecode(File('${dir.path}/expected.json').readAsStringSync())
            as Map<String, dynamic>;
    var total = 0;
    var right = 0;
    final misses = <String>[];
    for (final e in expected.entries) {
      final bytes = File('${dir.path}/${e.key}').readAsBytesSync();
      final t = (await ImportFileReader.read(
        bytes,
        fileName: e.key,
      )).tables.first;
      final entity = e.value['entity'] as String;
      final want = Map<String, dynamic>.from(e.value['map'] as Map);
      Map<String, (int, double)> got;
      if (entity == 'product') {
        final m = ColumnMapper.suggest(t);
        got = {
          for (final f in m.fields.entries)
            f.key.name: (f.value.column, f.value.confidence),
        };
      } else {
        final m = PartyMapper.suggest(PartyKind.values.byName(entity), t);
        got = {
          for (final f in m.fields.entries)
            f.key.name: (f.value.column, f.value.confidence),
        };
      }
      for (final w in want.entries) {
        total++;
        if (got[w.key]?.$1 == w.value) {
          right++;
        } else {
          misses.add(
            '${e.key}: ${w.key} متوقع ${w.value} وجاء ${got[w.key]?.$1}',
          );
        }
      }
      // حقل غير متوقع رُبط بثقة عالية = خطأ صامت.
      for (final g in got.entries) {
        if (!want.containsKey(g.key) && g.value.$2 >= 0.7) {
          misses.add('${e.key}: ${g.key} رُبط بالعمود ${g.value.$1} بلا داعٍ');
          total++;
        }
      }
    }
    final pct = right * 100 / total;
    // ignore: avoid_print
    print(
      'ربط الأعمدة: $right/$total = ${pct.toStringAsFixed(1)}%\n${misses.join('\n')}',
    );
    expect(pct, greaterThanOrEqualTo(95), reason: misses.join('\n'));
  });

  test('الحقل غير المعروف لا يُجبر', () {
    // لتأكيد أن أسماء الحقول في expected.json صحيحة.
    final names = {
      for (final f in ProductField.values) f.name,
      for (final f in PartyField.values) f.name,
    };
    final expected =
        jsonDecode(
              File('test/fixtures/import/expected.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    for (final e in expected.values) {
      for (final k in (e['map'] as Map).keys) {
        expect(names, contains(k));
      }
    }
  });
}
