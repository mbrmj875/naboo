// خطة الاستيراد، المرحلة 2: ما يُرسل للمساعد وما يُقبل منه.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/assist/import_assist_client.dart';
import 'package:naboo/import/raw_table.dart';

void main() {
  final t = RawTable.fromGrid('ورقة', [
    ['الزبون', 'رقم', 'الباقي'],
    for (var i = 0; i < 30; i++) ['زبون $i', '0770123456$i', '${i * 1000}'],
  ]);

  test('20 سطراً فقط، والهواتف مخفية الوسط', () {
    final b = ImportAssistClient.buildBody(
      entity: 'customer',
      table: t,
      fields: const [AssistField('name', 'الاسم', required: true)],
    );
    final rows = b['rows'] as List;
    expect(rows, hasLength(20));
    expect((rows.first as List)[1], '0770•••60');
    expect((rows.first as List)[0], 'زبون 0');
    expect(ImportAssistClient.mask('15000'), '15000');
  });

  test('يقبل الأعمدة في المدى فقط، ورسالة السقف تصل كما هي', () async {
    ImportAssistClient.debugInvoke = (_) async => {
      'map': {
        'name': {'col': 0, 'confidence': 0.9},
        'phone': {'col': 7, 'confidence': 0.9},
      },
    };
    final m = await ImportAssistClient.mapColumns(
      entity: 'customer',
      table: t,
      fields: const [AssistField('name', 'الاسم')],
    );
    expect(m.keys, ['name']);
    ImportAssistClient.debugInvoke = (_) async => {
      'error': 'cap',
      'messageAr': 'انتهت مساعدات اليوم (30).',
    };
    await expectLater(
      ImportAssistClient.mapColumns(
        entity: 'customer',
        table: t,
        fields: const [],
      ),
      throwsA(
        isA<ImportAssistException>().having(
          (e) => e.messageAr,
          'm',
          contains('30'),
        ),
      ),
    );
    ImportAssistClient.debugInvoke = null;
  });
}
