// خطة الاستيراد، المرحلة 4: صفحات الدفتر ← جدول ← CSV.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:naboo/import/pages/page_read.dart';
import 'package:naboo/import/sources/import_file_reader.dart';

void main() {
  final jpg = Uint8List.fromList(
    img.encodeJpg(img.Image(width: 10, height: 10)),
  );

  test('الصورة الكبيرة تُصغَّر JPEG، والتالفة برسالة', () {
    final big = Uint8List.fromList(
      img.encodePng(img.Image(width: 4000, height: 3000)),
    );
    final out = img.decodeJpg(PageReader.prepareImage(big))!;
    expect(out.width, PageReader.maxSide);
    expect(out.height, 1350);
    expect(
      () => PageReader.prepareImage(Uint8List.fromList([1, 2, 3])),
      throwsA(isA<PageReadException>()),
    );
  });

  test('القراءة: المشطوب مستبعد، وغير الواضح معدود حتى يُكتب', () async {
    Map<String, Object?>? sent;
    PageReader.debugInvoke = (b) async {
      sent = b;
      return {
        'page': {
          'headers': ['الاسم', 'المبلغ'],
          'rows': [
            ['علي حسن', '25000'],
            ['أبو زينب', ''],
            ['حيدر', '10000'],
          ],
          'unclear': [
            [1, 1],
          ],
          'crossed': [2],
        },
      };
    };
    addTearDown(() => PageReader.debugInvoke = null);
    final p = ReadPage(jpg);
    await PageReader.read('customer', p);
    expect(sent!['op'], 'read_page');
    expect(sent!['entity'], 'customer');
    expect('${sent!['image']}', startsWith('data:image/jpeg;base64,'));
    expect(p.done, isTrue);
    expect(p.excluded, {2});
    expect(p.unclearLeft, 1);
    p.rows[1][1] = '7500';
    expect(p.unclearLeft, 0);
  });

  test('خلية فيها علامة تخمين تُفرَّغ وتُعلَّم غير واضحة', () {
    final p = ReadPage(jpg)
      ..apply({
        'headers': ['الاسم', 'المبلغ'],
        'rows': [
          ['علي تكسي', '*7500'],
          ['أم حيدر', '9000'],
          ['حسن', '12?00'],
          ['سجاد', '15000…'],
        ],
        'unclear': [],
        'crossed': [],
      });
    expect(p.rows[0][1], '');
    expect(p.rows[1][1], '9000');
    expect(p.unclear, {(0, 1), (2, 1), (3, 1)});
    expect(p.unclearLeft, 3);
  });

  test('الخطأ والسقف برسالة الخادم', () async {
    PageReader.debugInvoke = (_) async => {
      'error': 'cap',
      'messageAr': 'انتهت مساعدات اليوم (30).',
    };
    addTearDown(() => PageReader.debugInvoke = null);
    await expectLater(
      PageReader.read('customer', ReadPage(jpg)),
      throwsA(
        isA<PageReadException>().having(
          (e) => e.messageAr,
          'm',
          contains('اليوم'),
        ),
      ),
    );
  });

  test('CSV من عدة صفحات يقرؤه قارئ الاستيراد نفسه', () async {
    final a = ReadPage(jpg)
      ..apply({
        'headers': ['الاسم', 'المبلغ'],
        'rows': [
          ['علي، حسن', '25000'],
          ['مشطوب', '1'],
        ],
        'crossed': [1],
      });
    final failed = ReadPage(jpg)..error = 'x';
    final b = ReadPage(jpg)
      ..apply({
        'headers': ['الاسم', 'المبلغ', 'الهاتف'],
        'rows': [
          ['زينب "أم علي"', '5000', '07701234567'],
          ['', '', ''],
        ],
      });
    final csv = PageReader.toCsv([a, failed, b]);
    final t = (await ImportFileReader.read(
      Uint8List.fromList(utf8.encode(csv)),
      fileName: 'دفتر.csv',
    )).tables.single;
    expect(t.headers, ['الاسم', 'المبلغ', 'الهاتف', 'الصفحة']);
    expect(t.rows.length, 2);
    expect(t.rows[0].cell(0), 'علي، حسن');
    expect(t.rows[0].cell(3), '1');
    expect(t.rows[1].cell(0), 'زينب "أم علي"');
    expect(t.rows[1].cell(3), '3');
  });
}
