import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/printing/receipt_model.dart';
import 'package:naboo/printing/receipt_people.dart';
import 'package:naboo/utils/iraqi_phone.dart';

void main() {
  group('IraqiPhone.local', () {
    test('country code forms become 07', () {
      for (final raw in [
        '+9647701234567',
        '009647701234567',
        '9647701234567',
        '+964 770 123 4567',
        '7701234567',
        '07701234567',
      ]) {
        expect(IraqiPhone.local(raw), '07701234567', reason: raw);
      }
    });

    test('local numbers keep how they were written', () {
      expect(IraqiPhone.local('0770 123 4567'), '0770 123 4567');
      expect(IraqiPhone.local('٠٧٧٠١٢٣٤٥٦٧'), '٠٧٧٠١٢٣٤٥٦٧');
    });

    test('pretty groups a mobile on one unbreakable line', () {
      expect(IraqiPhone.pretty('+9647701234567'), '0770\u00A0123\u00A04567');
      expect(IraqiPhone.pretty('0770 123 4567'), '0770 123 4567');
      expect(IraqiPhone.pretty('+964 40 123456'), '040123456');
    });

    test('landline keeps its area zero', () {
      expect(IraqiPhone.local('+964 40 123456'), '040123456');
    });

    test('text and foreign numbers stay as written', () {
      expect(IraqiPhone.local(''), '');
      expect(IraqiPhone.local(null), '');
      expect(IraqiPhone.local('لا يوجد'), 'لا يوجد');
      expect(IraqiPhone.local('+971501234567'), '+971501234567');
    });
  });

  group('ReceiptPeople', () {
    final names = {
      'owner@gmail.com': 'محمد علي',
      'ahmed_1234': 'أحمد',
      'plain@gmail.com': 'plain@gmail.com',
    };

    test('login names become real names', () {
      expect(ReceiptPeople.pick('Owner@Gmail.com', names), 'محمد علي');
      expect(ReceiptPeople.pick('ahmed_1234', names), 'أحمد');
    });

    test('an email is never printed', () {
      expect(ReceiptPeople.pick('plain@gmail.com', names), '');
      expect(ReceiptPeople.pick('who@x.com', names), '');
    });

    test('unknown non-email name stays', () {
      expect(ReceiptPeople.pick('الكاشير', names), 'الكاشير');
    });

    test('resolve swaps only the cashier section', () async {
      ReceiptPeople.clearCache();
      ReceiptPeople.loadNames = () async => names;
      addTearDown(ReceiptPeople.clearCache);
      final doc = ReceiptDocument(
        kind: ReceiptKind.directSale,
        date: DateTime(2026, 11, 30),
        fields: const [
          ReceiptField('العميل', 'owner@gmail.com', section: ReceiptSection.customer),
          ReceiptField('الكاشير', 'owner@gmail.com', section: ReceiptSection.cashier),
          ReceiptField('المستلم', 'who@x.com', section: ReceiptSection.cashier),
        ],
      );
      final out = await ReceiptPeople.resolve(doc);
      expect(out.fields.map((f) => '${f.label}=${f.value}'), [
        'العميل=owner@gmail.com',
        'الكاشير=محمد علي',
      ]);
    });
  });
}
