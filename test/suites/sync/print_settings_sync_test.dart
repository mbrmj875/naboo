// دمج صف print_settings الوارد: الفارغ لا يمسح المعبأ، والمعبأ يملأ الفارغ،
// والطابعة وحجم الورق تبقى للجهاز.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/print_settings_sync.dart';

Map<String, dynamic> row(Map<String, dynamic> payload, String at) => {
      'id': 1,
      'payload': jsonEncode(payload),
      'updatedAt': at,
    };

void main() {
  const old = '2026-01-01T00:00:00.000Z';
  const later = '2026-12-01T00:00:00.000Z';
  final blank = {'paperFormat': 'thermal80', 'storeTitleLine': ''};
  final named = {'paperFormat': 'a4', 'storeTitleLine': 'محل البصرة'};

  test('blank rows: no name, address, logo or phone', () {
    expect(PrintSettingsSync.isBlank(row(blank, old)), isTrue);
    expect(PrintSettingsSync.isBlank({'payload': ''}), isTrue);
    expect(PrintSettingsSync.isBlank({'payload': 'not json'}), isTrue);
    expect(PrintSettingsSync.isBlank(row({'storePhones': [' ']}, old)), isTrue);
    expect(PrintSettingsSync.isBlank(row({'storePhones': ['0770']}, old)),
        isFalse);
    expect(PrintSettingsSync.isBlank(row(named, old)), isFalse);
  });

  test('a newer blank row never wipes a named shop', () {
    expect(PrintSettingsSync.decide(row(named, old), row(blank, later)),
        PrintSettingsDecision.keepLocal);
  });

  test('a named row fills a newer blank one', () {
    expect(PrintSettingsSync.decide(row(blank, later), row(named, old)),
        PrintSettingsDecision.takeIncoming);
  });

  test('two named rows: the newer one wins', () {
    expect(PrintSettingsSync.decide(row(named, old), row(named, later)),
        PrintSettingsDecision.byTime);
  });

  test('printer and paper size stay with this device', () {
    final mine = row({
      'paperFormat': 'thermal58',
      'thermalEscPosEnabled': true,
      'thermalLanHost': '192.168.1.50',
      'storeTitleLine': 'قديم',
    }, old);
    final theirs = row({
      'paperFormat': 'a4',
      'thermalLanHost': '10.0.0.9',
      'thermalLanPort': 9100,
      'storeTitleLine': 'جديد',
      'storePhones': ['07701234567'],
    }, later);
    final out = PrintSettingsSync.keepDeviceFields(mine, theirs);
    final p = jsonDecode(out['payload'] as String) as Map;
    expect(p['storeTitleLine'], 'جديد');
    expect(p['storePhones'], ['07701234567']);
    expect(p['paperFormat'], 'thermal58');
    expect(p['thermalEscPosEnabled'], true);
    expect(p['thermalLanHost'], '192.168.1.50');
    expect(p.containsKey('thermalLanPort'), isFalse);
    expect(out['updatedAt'], later);
  });
}
