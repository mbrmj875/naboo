// خطة الاستيراد، المرحلتان 5 و6: الملف الوارد، رفع QR، بطاقة أول تشغيل،
// وسجل أسباب الرفض.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/import_reject_log.dart';
import 'package:naboo/import/incoming/incoming_import_file.dart';
import 'package:naboo/import/incoming/qr_upload_client.dart';
import 'package:naboo/import/sources/import_file_reader.dart';
import 'package:naboo/import/ui/import_first_run_card.dart';

class _FakeBackend implements QrUploadBackend {
  final calls = <String>[];
  Map<String, dynamic> createReply = {
    'code': 'K7QW2MZP',
    'expires_at': '2026-11-30T10:15:00Z',
  };
  Map<String, dynamic> statusReply = {'state': 'waiting'};
  bool failDownload = false;

  @override
  Future<Map<String, dynamic>> rpc(String fn, Map<String, dynamic> p) async {
    calls.add('rpc:$fn:${p['p_code'] ?? ''}');
    return switch (fn) {
      'import_upload_create' => createReply,
      'import_upload_status' => statusReply,
      _ => <String, dynamic>{},
    };
  }

  @override
  Future<Uint8List> download(String path) async {
    calls.add('download:$path');
    if (failDownload) throw Exception('x');
    return Uint8List.fromList([1, 2, 3]);
  }

  @override
  Future<void> remove(String path) async => calls.add('remove:$path');
}

void main() {
  group('الملف الوارد', () {
    test('الأنواع المقبولة فقط', () {
      expect(IncomingImportFiles.isSupportedName('زبائن.XLSX'), isTrue);
      expect(IncomingImportFiles.isSupportedName('a.csv'), isTrue);
      expect(IncomingImportFiles.isSupportedName('MorabaaDB.sqlite'), isTrue);
      expect(IncomingImportFiles.isSupportedName('photo.jpg'), isFalse);
      expect(IncomingImportFiles.isSupportedName('noext'), isFalse);
      expect(IncomingImportFiles.isSupportedName('a.'), isFalse);
    });

    test('الاسم من مسار أندرويد وويندوز', () {
      expect(
        IncomingImportFiles.baseName('/data/cache/shared_import/مواد.xlsx'),
        'مواد.xlsx',
      );
      expect(
        IncomingImportFiles.baseName(r'C:\Users\Ali\Desktop\old.csv'),
        'old.csv',
      );
    });

    test('يقرأ نسخة المؤقت ثم يحذفها، ويترك ملف المستخدم', () async {
      final dir = await Directory.systemTemp.createTemp('incoming');
      final tmp = File('${dir.path}/مواد.csv')..writeAsStringSync('a,b\n1,2');
      final own = File('${dir.path}/own.csv')..writeAsStringSync('x\n1');
      final files = IncomingImportFiles.instance;

      await files.takePath(tmp.path, deleteAfter: true);
      final f = files.consume();
      expect(f?.name, 'مواد.csv');
      expect(f?.bytes.length, 7);
      expect(tmp.existsSync(), isFalse);
      expect(files.consume(), isNull, reason: 'يُؤخذ مرة واحدة');

      await files.takePath(own.path, deleteAfter: false);
      expect(files.consume()?.name, 'own.csv');
      expect(own.existsSync(), isTrue);

      final img = File('${dir.path}/x.jpg')..writeAsStringSync('no');
      await files.takePath(img.path, deleteAfter: true);
      expect(files.consume(), isNull);
      await dir.delete(recursive: true);
    });
  });

  group('رفع QR', () {
    late _FakeBackend b;
    setUp(() => b = _FakeBackend()..calls.clear());
    tearDown(() => QrUploadClient.debugBackend = null);

    test('رمز جديد، والسقف برسالة واضحة', () async {
      QrUploadClient.debugBackend = b;
      final c = await QrUploadClient.create();
      expect(c.code, 'K7QW2MZP');
      expect(QrUploadClient.pageUrl(c.code), 'https://naboo.fun/u/#K7QW2MZP');

      b.createReply = {'error': 'rate'};
      await expectLater(
        QrUploadClient.create(),
        throwsA(
          isA<QrUploadException>().having(
            (e) => e.messageAr,
            'msg',
            contains('ساعة'),
          ),
        ),
      );
    });

    test('الحالات', () async {
      QrUploadClient.debugBackend = b;
      for (final (raw, want) in [
        ('waiting', QrUploadState.waiting),
        ('ready', QrUploadState.ready),
        ('expired', QrUploadState.expired),
        ('consumed', QrUploadState.gone),
        ('not_found', QrUploadState.gone),
      ]) {
        b.statusReply = {'state': raw};
        expect((await QrUploadClient.status('K7QW2MZP')).state, want);
      }
    });

    test('الاستلام: تنزيل ثم حذف من الخادم ثم إغلاق الرمز', () async {
      QrUploadClient.debugBackend = b;
      const s = QrUploadStatus(
        QrUploadState.ready,
        path: 'K7QW2MZP/file.xlsx',
        fileName: 'زبائن المحل.xlsx',
      );
      final f = await QrUploadClient.take('K7QW2MZP', s);
      expect(f.name, 'زبائن المحل.xlsx');
      expect(f.bytes, [1, 2, 3]);
      expect(b.calls, [
        'download:K7QW2MZP/file.xlsx',
        'remove:K7QW2MZP/file.xlsx',
        'rpc:import_upload_consume:K7QW2MZP',
      ]);

      b
        ..calls.clear()
        ..failDownload = true;
      await expectLater(
        QrUploadClient.take('K7QW2MZP', s),
        throwsA(isA<QrUploadException>()),
      );
      expect(b.calls, [
        'download:K7QW2MZP/file.xlsx',
      ], reason: 'لا حذف بلا تنزيل');
    });
  });

  group('أسباب الرفض', () {
    test('رموز ثابتة لا تحمل قيم الملف', () {
      expect(ImportRejectLog.partyCode('بلا اسم'), 'no_name');
      expect(ImportRejectLog.partyCode('سطر مجموع، ليس زبون'), 'total_row');
      expect(
        ImportRejectLog.partyCode('الرصيد بالدولار — اكتب سعر الصرف أولاً'),
        'usd_no_rate',
      );
      expect(
        ImportRejectLog.partyCode('مكرر في الملف (الهاتف نفسه في السطر 4)'),
        'dup_phone_in_file',
      );
      expect(
        ImportRejectLog.partyCode('مكرر في الملف (الاسم نفسه في السطر 9)'),
        'dup_name_in_file',
      );
      expect(
        ImportRejectLog.partyCode('الرصيد «ألف» غير مفهوم'),
        'bad_balance',
      );
      expect(
        ImportRejectLog.partyCode('رقم اللوحة «؟؟» غير مفهوم'),
        'bad_plate',
      );
      expect(
        ImportRejectLog.partyCode('مكررة في الملف (السطر 3)'),
        'dup_plate_in_file',
      );
      expect(ImportRejectLog.partyCode('شيء جديد'), 'other');
    });

    test('الحمولة: رموز وأعداد فقط', () async {
      Map<String, Object?>? sent;
      ImportRejectLog.debugSend = (p) async => sent = p;
      ImportRejectLog.send(
        ImportRejectLog.payload(
          entity: 'customer',
          fileKind: ImportFileKind.xlsx,
          totalRows: 120,
          reasons: {'no_name': 3},
        ),
      );
      await Future<void>.delayed(Duration.zero);
      ImportRejectLog.debugSend = null;
      expect(sent, {
        'p_entity': 'customer',
        'p_file_kind': 'xlsx',
        'p_total': 120,
        'p_reasons': {'no_name': 3},
      });
    });
  });

  test('بطاقة أول تشغيل: صاحب محل جديد فقط', () {
    bool show({
      bool owner = true,
      bool can = true,
      bool dismissed = false,
      int sales = 0,
      int batches = 0,
    }) => ImportFirstRunCard.shouldShow(
      isOwner: owner,
      canImport: can,
      dismissed: dismissed,
      salesCount: sales,
      importBatches: batches,
    );
    expect(show(), isTrue);
    expect(show(owner: false), isFalse);
    expect(show(can: false), isFalse);
    expect(show(dismissed: true), isFalse);
    expect(show(sales: 1), isFalse);
    expect(show(batches: 1), isFalse);
  });
}
