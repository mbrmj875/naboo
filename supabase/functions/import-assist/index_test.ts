import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { buildPrompt, sanitizeMap } from './index.ts';

const fields = [
  { key: 'name', label: 'الاسم', required: true },
  { key: 'phone', label: 'الهاتف' },
  { key: 'balance', label: 'الدين' },
];

Deno.test('يقبل الحقول المعروفة والأعمدة في المدى فقط', () => {
  const m = sanitizeMap({
    map: {
      name: { col: 0, confidence: 0.9 },
      phone: { col: 9, confidence: 0.9 },
      ghost: { col: 1, confidence: 1 },
      balance: { col: 2, confidence: 3 },
    },
  }, fields, 3);
  assertEquals(m, { name: { col: 0, confidence: 0.9 }, balance: { col: 2, confidence: 1 } });
});

Deno.test('العمود الواحد لحقل واحد: الأعلى ثقة يفوز', () => {
  const m = sanitizeMap({
    map: { name: { col: 1, confidence: 0.4 }, phone: { col: 1, confidence: 0.8 } },
  }, fields, 3);
  assertEquals(Object.keys(m), ['phone']);
});

Deno.test('رد فارغ أو غريب لا يكسر', () => {
  assertEquals(sanitizeMap(null, fields, 3), {});
  assertEquals(sanitizeMap({ map: 'x' }, fields, 3), {});
});

Deno.test('الطلب فيه العناوين والأمثلة فقط', () => {
  const p = buildPrompt('customer', fields, ['الزبون', 'رقم'], [['علي', '0770'], ['حسن', '']]);
  assertEquals(p.includes('0: «الزبون» أمثلة: «علي»، «حسن»'), true);
  assertEquals(p.includes('1: «رقم» أمثلة: «0770»'), true);
});

import { pagePrompt, sanitizePage } from './index.ts';

Deno.test('صفحة: جدول مستطيل، أرقام إنكليزية، وعلامات في المدى فقط', () => {
  const p = sanitizePage({
    headers: ['الاسم', ''],
    rows: [['علي', '٢٥٠٠٠'], ['حسن'], 'نص', ['زينب', '10000', 'زائد']],
    unclear: [[1, 1], [1, 1], [9, 0], [0, 7], 'x'],
    crossed: [3, 0, 0, 12],
  });
  assertEquals(p.headers, ['الاسم', 'عمود 2', 'عمود 3']);
  assertEquals(p.rows, [
    ['علي', '25000', ''],
    ['حسن', '', ''],
    ['', '', ''],
    ['زينب', '10000', 'زائد'],
  ]);
  assertEquals(p.unclear, [[1, 1]]);
  assertEquals(p.crossed, [0, 3]);
});

Deno.test('صفحة فارغة أو رد غريب', () => {
  assertEquals(sanitizePage(null), { headers: [], rows: [], unclear: [], crossed: [] });
  assertEquals(sanitizePage({ rows: [] }).rows, []);
});

Deno.test('تعليمات الصفحة تمنع التخمين وتحفظ المشطوب', () => {
  const t = pagePrompt('customer');
  assertEquals(t.includes('لا تخمّن'), true);
  assertEquals(t.includes('crossed'), true);
  assertEquals(t.includes('زبائن'), true);
});
