import { assert, assertEquals } from 'jsr:@std/assert@1';
import {
  buildOilCardLines,
  fitOilCardLines,
  hasOilCardLines,
  OIL_CARD_MAX_LINES,
  oilCardLineTemplate,
  oilCardLineTemplates,
} from './oil_card_lines.ts';
import { chooseOilCardLineTemplate } from '../notifications/channels/whatsapp.ts';

const full: Record<string, string> = {
  customer: 'باقر',
  shop: 'مركز بابل',
  line_car: '🚗 *السيارة:* تويوتا',
  line_odometer: '🔢 *العداد:* 120500 كم',
  line_oil: '🛢️ *الزيت:* توتال',
  line_hyd_gear: '🧴 *هيدروليك القير:* موبيل',
  line_hyd_power: '🧴 *هيدروليك الباور:* من العميل',
  line_filters: '🔧 *الفلتر:* تويوتا',
  line_products: '🛒 *المنتجات:* منظف',
  line_services: '📋 *الخدمات:* غسل',
  line_discount: '🏷️ *الخصم:* 5,000 د.ع',
  line_payment: '💰 *الإجمالي:* 45,000 د.ع',
  line_employee: '👨‍🔧 *الفني:* علي',
  line_notes: '📝 *ملاحظات:* صوت',
};

Deno.test('قوالب الأسطر: 1..8، معاملاتها = 2 + عدد الأسطر، والمثال بنفس العدد', () => {
  assertEquals(oilCardLineTemplates.length, OIL_CARD_MAX_LINES);
  for (const [i, spec] of oilCardLineTemplates.entries()) {
    const n = i + 1;
    assertEquals(spec.name, `oil_card_l${n}_ar`);
    assertEquals(spec.paramKeys.length, n + 2);
    assertEquals(spec.exampleBodyParams.length, n + 2);
    const placeholders = spec.bodyText.match(/\{\{\d+\}\}/g) ?? [];
    assertEquals(placeholders.length, n + 2);
    // ميتا ترفض متغيراً في بداية النص أو نهايته، وتحية محايدة (قد لا يكون غيار زيت).
    assert(!spec.bodyText.trim().startsWith('{{'));
    assert(!spec.bodyText.trim().endsWith('}}'));
    assert(!spec.bodyText.includes('لغيار الزيت'));
  }
});

Deno.test('بلا أسطر: التطبيق القديم يبقى على قالبه', () => {
  assertEquals(hasOilCardLines({ customer: 'x', car: 'y' }), false);
  assertEquals(hasOilCardLines({ line_oil: 'x' }), true);
});

Deno.test('بيع منتج فقط → سطران بالترتيب', () => {
  const lines = buildOilCardLines({
    line_payment: '💰 الدفع',
    line_products: '🛒 منتج',
  });
  assertEquals(lines, ['🛒 منتج', '💰 الدفع']);
});

Deno.test('المخفي من الإعدادات والشرطة الفارغة لا يظهران', () => {
  const lines = buildOilCardLines(
    { line_oil: 'زيت', line_employee: 'علي', line_notes: '-', line_car: '  ' },
    ['employee'],
  );
  assertEquals(lines, ['زيت']);
});

Deno.test('12 سطراً تُدمج إلى 8 بدءاً بالهيدروليك ثم الفني والملاحظات', () => {
  const lines = buildOilCardLines(full);
  assertEquals(lines.length, OIL_CARD_MAX_LINES);
  assert(lines.some((l) => l.includes('القير') && l.includes('الباور')));
  assert(lines.some((l) => l.includes('الفني') && l.includes('ملاحظات')));
  assertEquals(lines[0], full.line_car);
});

Deno.test('أسطر بسطر جديد تُنظَّف لمعامل ميتا', () => {
  const [line] = buildOilCardLines({ line_notes: 'أ\nب' });
  assert(!line.includes('\n'));
});

Deno.test('الرسالة كلها تبقى تحت حد ميتا 1024', () => {
  const long = Array.from({ length: 8 }, () => 'ا'.repeat(300));
  const fitted = fitOilCardLines(long, 'باقر', 'مركز بابل');
  const body = oilCardLineTemplate(8).bodyText
    .replace('{{1}}', 'باقر')
    .replace('{{2}}', 'مركز بابل')
    .replace(/\{\{(\d+)\}\}/g, (_, d) => fitted[Number(d) - 3]);
  assert(body.length <= 1024, `length ${body.length}`);
  // الأسطر القصيرة لا تُقص
  assertEquals(fitOilCardLines(['قصير'], 'a', 'b'), ['قصير']);
});

function fakeDb(approved: string[], hidden: string[] = []) {
  return {
    from(table: string) {
      const q: Record<string, unknown> = {};
      const chain = {
        select: () => chain,
        eq: (k: string, v: unknown) => {
          q[k] = v;
          return chain;
        },
        maybeSingle: () =>
          Promise.resolve({
            data: table === 'wa_oil_card_settings' ? { hidden_fields: hidden } : null,
          }),
        then: (res: (v: unknown) => unknown) =>
          res({
            data: table === 'tenant_whatsapp_templates'
              ? approved.map((n) => ({ template_name: n, status: 'approved' }))
              : [],
          }),
      };
      return chain;
    },
  };
}

Deno.test('القناة: قالب الأسطر المعتمد يُختار بعدد الأسطر مع معاملاته', async () => {
  const vars = { customer: 'باقر', shop: 'بابل', line_oil: 'زيت', line_payment: 'دفع' };
  // deno-lint-ignore no-explicit-any
  const hit = await chooseOilCardLineTemplate(fakeDb(['oil_card_l2_ar']) as any, 't', 'dualhook', vars);
  assert(hit);
  assertEquals(hit.spec.name, 'oil_card_l2_ar');
  const params = hit.spec.paramKeys.map((k) => hit.variables[k]);
  assertEquals(params, ['باقر', 'بابل', 'زيت', 'دفع']);
});

Deno.test('القناة: غير معتمد → null (يبقى القالب القديم)', async () => {
  const vars = { customer: 'باقر', shop: 'بابل', line_oil: 'زيت' };
  // deno-lint-ignore no-explicit-any
  const miss = await chooseOilCardLineTemplate(fakeDb(['oil_card_l2_ar']) as any, 't', 'dualhook', vars);
  assertEquals(miss, null);
});

Deno.test('القناة: المخفي يغيّر العدد', async () => {
  const vars = { customer: 'باقر', shop: 'بابل', line_oil: 'زيت', line_employee: 'علي' };
  const hit = await chooseOilCardLineTemplate(
    // deno-lint-ignore no-explicit-any
    fakeDb(['oil_card_l1_ar'], ['employee']) as any,
    't',
    'cloud_api',
    vars,
  );
  assertEquals(hit?.spec.name, 'oil_card_l1_ar');
});
