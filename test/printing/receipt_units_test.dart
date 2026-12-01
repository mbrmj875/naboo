// و6: الإيصال يطبع الوحدة كما بيعت: «2 كرتون × 110,000».
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:naboo/models/invoice.dart';
import 'package:naboo/printing/receipt_builders.dart';
import 'package:naboo/services/units/product_units.dart';

void main() {
  setUpAll(() => initializeDateFormatting('en'));

  test('سطر بالكرتون: الكمية 2 بوحدة «كرتون» والسعر 110,000 للكرتون', () {
    final inv = Invoice(
      id: 9,
      customerName: 'زبون نقدي',
      date: DateTime(2026, 11, 30, 12),
      type: InvoiceType.cash,
      items: [
        InvoiceItem(
          productName: 'بيبسي',
          quantity: 96,
          price: 110000,
          total: 220000,
          unitVariantId: 7,
          unitLabel: 'كرتون',
          unitFactor: 48,
          enteredQty: 2,
          baseQty: 96,
        ),
      ],
      discount: 0,
      tax: 0,
      advancePayment: 0,
      total: 220000,
    );
    final doc = ReceiptBuilders.fromInvoice(inv);
    final l = doc.lines.single;
    expect(l.quantity, 2);
    expect(l.unit, 'كرتون');
    expect(l.unitPriceFils, 110000 * 1000);
    expect(l.totalFils, 220000 * 1000);
  });

  test('و7: إرجاع 10 قطع من كرتون 110,000 = 22,917، ويُطبع بالقطع', () {
    final share = ProductUnits.partialReturnPrice(
      unitSoldPrice: 110000,
      factor: 48,
      baseQtyReturned: 10,
    );
    final ret = Invoice(
      id: 10,
      customerName: 'زبون نقدي',
      date: DateTime(2026, 11, 30, 13),
      type: InvoiceType.cash,
      isReturned: true,
      items: [
        InvoiceItem(
          productName: 'بيبسي',
          quantity: 10,
          price: 110000,
          total: 10 / 48 * 110000,
          unitVariantId: 7,
          unitLabel: 'كرتون',
          unitFactor: 48,
          enteredQty: 10 / 48,
          baseQty: 10,
        ),
      ],
      discount: 0,
      tax: 0,
      advancePayment: 0,
      total: share,
    );
    final l = ReceiptBuilders.saleReturn(ret).lines.single;
    expect(l.quantity, 10);
    expect(l.unit, isNull);
    expect(l.name, contains('من كرتون'));
    expect((l.totalFils / 1000).round(), 22917);
    expect(((l.unitPriceFils ?? 0) / 1000).round(), 2292);
  });
}
