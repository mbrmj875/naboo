// المرحلة 3 من docs/specs/oil_card_whatsapp_shape_plan_ar.md — وضع الصورة:
// الصورة لا تؤخر البطاقة ولا تُسقطها؛ أي فشل → نص.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/verticals/oil_change/services/oil_change_whatsapp_card_image.dart';

void main() {
  final svc = OilChangeWhatsappCardImageService.instance;
  final png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);
  final now = DateTime.fromMillisecondsSinceEpoch(1764750000000);
  late List<String> uploaded;
  late int renders;

  setUp(() {
    svc.resetForTest();
    uploaded = [];
    renders = 0;
    svc.loadMode = (_) async => 'image';
    svc.renderPng = (_, _) async {
      renders++;
      return png;
    };
    svc.upload = (path, _) async => uploaded.add(path);
  });

  tearDown(svc.resetForTest);

  test('وضع الصورة: يرسم ويرفع في مجلد الحساب ويعيد المسار', () async {
    final path = await svc.prepare(
      userId: 'u1',
      invoiceId: 55,
      orderId: 9,
      now: now,
    );
    expect(path, 'u1/o9_1764750000000.png');
    expect(uploaded, [path]);
    // يطابق ما تقبله البوابة: مجلد المحل + اسم بسيط.
    expect(RegExp(r'^u1/[A-Za-z0-9_-]{1,80}\.png$').hasMatch(path!), isTrue);
  });

  test('بلا رقم بطاقة: الاسم من الفاتورة', () async {
    final path = await svc.prepare(userId: 'u1', invoiceId: 55, now: now);
    expect(path, 'u1/i55_1764750000000.png');
  });

  test('وضع النص: لا رسم ولا رفع', () async {
    svc.loadMode = (_) async => 'text';
    expect(await svc.prepare(userId: 'u1', invoiceId: 55), isNull);
    expect(renders, 0);
    expect(uploaded, isEmpty);
  });

  test('بلا فاتورة أو حساب: لا شيء', () async {
    expect(await svc.prepare(userId: 'u1', invoiceId: null), isNull);
    expect(await svc.prepare(userId: 'u1', invoiceId: 0), isNull);
    expect(await svc.prepare(userId: '', invoiceId: 5), isNull);
    expect(renders, 0);
  });

  test(
    'فشل الرسم أو الرفع أو قراءة الوضع → null (البطاقة تذهب نصاً)',
    () async {
      svc.renderPng = (_, _) async => throw StateError('render');
      expect(await svc.prepare(userId: 'u1', invoiceId: 55), isNull);

      svc.renderPng = (_, _) async => png;
      svc.upload = (_, _) async => throw StateError('offline');
      expect(await svc.prepare(userId: 'u1', invoiceId: 55), isNull);

      svc.resetForTest();
      svc.loadMode = (_) async => throw StateError('no net');
      expect(await svc.prepare(userId: 'u1', invoiceId: 55), isNull);
    },
  );

  test('صورة فارغة أو أكبر من الحد → null', () async {
    svc.renderPng = (_, _) async => Uint8List(0);
    expect(await svc.prepare(userId: 'u1', invoiceId: 55), isNull);
    svc.renderPng = (_, _) async =>
        Uint8List(OilChangeWhatsappCardImageService.maxBytes + 1);
    expect(await svc.prepare(userId: 'u1', invoiceId: 55), isNull);
    expect(uploaded, isEmpty);
  });

  test('بطء أكثر من المهلة → null بلا انتظار الرفع', () async {
    svc.timeout = const Duration(milliseconds: 50);
    svc.upload = (_, _) => Completer<void>().future; // لا ينتهي أبداً
    expect(await svc.prepare(userId: 'u1', invoiceId: 55), isNull);
  });

  test('الوضع يُحفظ مؤقتاً: قراءة واحدة لعدة بطاقات', () async {
    var reads = 0;
    svc.loadMode = (_) async {
      reads++;
      return 'image';
    };
    await svc.prepare(userId: 'u1', invoiceId: 1);
    await svc.prepare(userId: 'u1', invoiceId: 2);
    expect(reads, 1);
    svc.forgetMode();
    await svc.prepare(userId: 'u1', invoiceId: 3);
    expect(reads, 2);
  });
}
