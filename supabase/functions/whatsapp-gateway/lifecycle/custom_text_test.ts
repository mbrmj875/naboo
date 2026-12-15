import { assert, assertEquals, assertStringIncludes } from 'jsr:@std/assert@1';
import {
  compileCustomText,
  customTextHasPromo,
  customTextMetaName,
  customTextProblem,
  customTextSpec,
  customTextValues,
} from './custom_text.ts';

const CARD = 'أهلاً {الاسم}، شكراً لزيارتكم {المحل}.\n' +
  'سيارتك {السيارة} تبدّل زيتها اليوم: {التفاصيل}\n' +
  'الغيار القادم عند {الغيار_القادم}، ننتظركم.';

Deno.test('التحويل يرقّم بترتيب الظهور ويكرر الرقم للمتغير نفسه', () => {
  const c = compileCustomText('oil_card', 'مرحباً {الاسم} في {المحل}، يا {الاسم} أهلاً بك.');
  assertEquals(c.body, 'مرحباً {{1}} في {{2}}، يا {{1}} أهلاً بك.');
  assertEquals(c.paramKeys, ['customer', 'shop']);
});

Deno.test('فحص النص: البداية والنهاية والمجهول والترويج', () => {
  assertEquals(customTextProblem('oil_card', CARD), null);
  assertEquals(customTextProblem('oil_card', '{الاسم} أهلاً بك عندنا'), 'starts_with_variable');
  assertEquals(customTextProblem('oil_card', 'أهلاً بك يا {الاسم}'), 'ends_with_variable');
  assertEquals(customTextProblem('oil_card', 'أهلاً {الزبون} شكراً لكم'), 'unknown_token');
  assertEquals(customTextProblem('debt', 'أهلاً {السيارة} شكراً لكم'), 'unknown_token');
  assertEquals(customTextProblem('oil_card', 'أهلاً {الاسم} {المحل} شكراً'), 'adjacent_variables');
  assertEquals(customTextProblem('oil_card', 'أهلاً {الاسم}، عندنا خصم على الزيت.'), 'promo_words');
  assert(customTextHasPromo('العرض اليوم فقط'));
  assert(!customTextHasPromo('شكراً لزيارتكم، نعرض عليكم تفاصيل الزيارة'));
});

Deno.test('الاسم عند ميتا ثابت للنص نفسه ويتغير بتغيّره', () => {
  const t = '12345678-aaaa-bbbb-cccc-000000000000';
  const a = customTextMetaName('oil_card', t, CARD);
  assertEquals(a, customTextMetaName('oil_card', t, CARD));
  assert(a.startsWith('oc_12345678_'));
  assert(customTextMetaName('debt', t, 'مرحباً {الاسم} عليك {المبلغ} شكراً').startsWith('dr_'));
  assert(a !== customTextMetaName('oil_card', t, CARD + ' أهلاً'));
});

Deno.test('القيم: التفاصيل من الأسطر سطراً واحداً، والفارغ له بديل', () => {
  const spec = customTextSpec('oil_card', 'oc_x', CARD);
  const v = customTextValues('oil_card', spec, {
    customer: 'باقر',
    shop: 'مركز النور',
    car: '-',
    odo_next: '125500 كم',
    oil_brand: 'توتال',
    oil_grade: '10W40',
    oil_size: '-',
    line_car: '🚗 *السيارة:* كامري',
    line_odometer: '🛢️ *الزيت:* توتال',
    line_employee: '👨‍🔧 *الفني:* علي',
  }, ['employee']);
  assertEquals(v.car, 'سيارتك');
  assertEquals(v.oil, 'توتال 10W40');
  assertEquals(v.details, '🚗 *السيارة:* كامري · 🛢️ *الزيت:* توتال');
  assert(!v.details.includes('\n'));
});

Deno.test('التفاصيل الطويلة تُقص حتى تبقى الرسالة تحت حد ميتا', () => {
  const spec = customTextSpec('oil_card', 'oc_x', CARD);
  const long: Record<string, string> = { customer: 'أ', shop: 'ب' };
  for (const k of ['car', 'odometer', 'oil', 'filters', 'products', 'services', 'payment', 'notes']) {
    long[`line_${k}`] = 'س'.repeat(160);
  }
  const v = customTextValues('oil_card', spec, long);
  const total = spec.bodyText.replace(/\{\{\d+\}\}/g, '').length +
    spec.paramKeys.reduce((n, k) => n + v[k].length, 0);
  assert(total <= 1000, `total ${total}`);
  assertStringIncludes(v.details, '…');
});

Deno.test('تذكير الغيار: متغيراته واسمه، والقديم oil_fu_ يُعرف', async () => {
  const { isLegacyFollowupName } = await import('./custom_text.ts');
  const body = 'مرحباً {الاسم}، سيارتك {السيارة} آخر قراءة {آخر_قراءة} والقادم {القراءة_اللاحقة} نراكم قريباً.';
  assertEquals(customTextProblem('followup', body), null);
  assertEquals(customTextProblem('followup', 'مرحباً {المبلغ} شكراً لكم'), 'unknown_token');
  assert(customTextMetaName('followup', '12345678-aaaa', body).startsWith('fu_12345678_'));
  assert(isLegacyFollowupName('oil_fu_12345678'));
  assert(!isLegacyFollowupName('fu_12345678_abc'));
  const c = compileCustomText('followup', body);
  assertEquals(c.paramKeys, ['customer', 'car', 'odo_current', 'odo_next']);
});
