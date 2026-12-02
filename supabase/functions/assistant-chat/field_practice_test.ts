import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { applyOrigin, originGuess, practiceSummary, vehicleKey } from './field_practice.ts';

Deno.test('practiceSummary: needs 3 shops, reports odometer band', () => {
  assertEquals(practiceSummary({ cards: 9, shops: 2, viscosity: [{ v: '5W-30', n: 9, shops: 2 }] }), null);
  const s = practiceSummary({
    cards: 54, shops: 5, liters_median: 4.25,
    viscosity: [{ v: '5W-30', n: 19, shops: 4 }, { v: '10W-30', n: 19, shops: 3 }, { v: '0W-20', n: 1, shops: 1 }],
    odo: { from_km: 200000, cards: 12, shops: 3, viscosity: [{ v: '10W-30', n: 9, shops: 3 }] },
  })!;
  assert(s.shops_viscosity.includes('5W-30 (19 مرة في 4 محلات)'));
  assert(!s.shops_viscosity.includes('0W-20'));
  assertEquals(s.shops_liters, '4.3 لتر غالباً');
  assert(s.shops_viscosity_this_odo.startsWith('لعداد فوق 200 ألف'));
});

Deno.test('applyOrigin: American car on an American manual drops the Gulf warning', () => {
  const row = { oil: '0W-20', oil_note: 'اللزوجة حسب الدليل الأمريكي' };
  const us = applyOrigin(row, 'official:US', 'us');
  assertEquals(us.oil_note, undefined);
  assertEquals(us.origin, 'وارد أمريكي');
  assert(String(applyOrigin(row, 'official:ME', 'us').origin_note).includes('الشرق الأوسط'));
  assertEquals(applyOrigin(row, 'official:US', 'gulf').oil_note, row.oil_note);
  assertEquals(applyOrigin(row, 'official:US', 'mars'), row);
});

Deno.test('originGuess and vehicleKey', () => {
  assert(originGuess('full', true)?.includes('أمريكي'));
  assertEquals(originGuess('full', undefined), null);
  assertEquals(vehicleKey(' 5npe 34af '), '5NPE34AF');
  assertEquals(vehicleKey('ab'), null);
});

Deno.test('practiceSummary: ready sentence with the odometer band', () => {
  const p = practiceSummary({
    cards: 39, shops: 3, liters_median: 4.2,
    viscosity: [{ v: '5W-30', n: 13, shops: 3 }, { v: '0W-20', n: 12, shops: 3 }],
    odo: { from_km: 200000, cards: 7, shops: 3, viscosity: [{ v: '10W-30', n: 4, shops: 2 }] },
  });
  assertEquals(p?.say, 'وأغلب المحلات اللي تستعمل نابو تضع لها 5W-30، وللعداد فوق 200 ألف أكثرها 10W-30.');
});
