import { assertEquals, assertNotEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import {
  campaignMetaName,
  campaignParamValues,
  campaignTemplateProblem,
  compileCampaignTemplate,
} from './campaign_template.ts';

/** نصوص wa_campaign_ready_catalog كما في migrations/20261210_wa_campaigns.sql (بعد تصحيح «اشتقنا لك»). */
const READY = {
  offer: 'مرحباً {الاسم}،\nعندنا عرض خاص لك في {المحل}:\n{العرض}\nننتظر زيارتك.',
  miss_you: 'مرحباً {الاسم}،\nمرّ وقت على آخر زيارة لسيارتك {السيارة} في {المحل}.\n{العرض}\nننتظرك.',
  new_arrival: 'مرحباً {الاسم}،\nوصل إلى {المحل}: {العرض}\nأهلاً بك في أي وقت.',
  eid: 'كل عام وأنتم بخير يا {الاسم}.\n{المحل} يهنئكم بالعيد ويتمنى لكم أياماً سعيدة.',
};

Deno.test('القوالب الجاهزة كلها مقبولة لقواعد ميتا', () => {
  for (const [k, body] of Object.entries(READY)) {
    assertEquals(campaignTemplateProblem(body), null, k);
  }
});

Deno.test('الترقيم بترتيب الظهور، والمتغير المكرر نفس الرقم', () => {
  const c = compileCampaignTemplate('أهلاً {المحل} يرحب بـ {الاسم}، و{المحل} ينتظرك.');
  assertEquals(c.body, 'أهلاً {{1}} يرحب بـ {{2}}، و{{1}} ينتظرك.');
  assertEquals(c.paramKeys, ['shop', 'customer']);
  assertEquals(c.examples.length, 2);
});

Deno.test('عرض خاص: القيم بترتيب القالب', () => {
  const c = compileCampaignTemplate(READY.offer);
  assertEquals(c.paramKeys, ['customer', 'shop', 'offer']);
  assertEquals(
    campaignParamValues(c, { customer: 'علي', shop: 'مركز الأمل', offer: 'خصم 10%' }),
    ['علي', 'مركز الأمل', 'خصم 10%'],
  );
});

Deno.test('قيمة فارغة تُستبدل، والأسطر والمسافات الكثيرة تُزال', () => {
  const c = compileCampaignTemplate(READY.miss_you);
  assertEquals(
    campaignParamValues(c, { customer: '', car: null, shop: 'م', offer: 'سطر\nثاني     هنا' }),
    ['زبوننا العزيز', 'سيارتك', 'م', 'سطر ثاني هنا'],
  );
});

Deno.test('مشاكل النص قبل الرفع', () => {
  assertEquals(campaignTemplateProblem(''), 'empty');
  assertEquals(campaignTemplateProblem('{الاسم} أهلاً بك في المحل اليوم'), 'starts_with_variable');
  assertEquals(campaignTemplateProblem('أهلاً بك يا صديقنا العزيز {الاسم}'), 'ends_with_variable');
  assertEquals(campaignTemplateProblem('أهلاً بك يا صديقنا العزيز {الاسم}.'), 'ends_with_variable');
  assertEquals(campaignTemplateProblem('أهلاً {الاسم} {المحل} نرحب بكم دائماً عندنا'), 'adjacent_variables');
  assertEquals(campaignTemplateProblem('أهلاً {{1}} بك'), 'raw_braces');
  assertEquals(campaignTemplateProblem('أهلاً {الزبون} بك عندنا اليوم'), 'unknown_token');
  assertEquals(campaignTemplateProblem('يا {الاسم} و{المحل} و{العرض} ok'), 'too_many_variables');
  assertEquals(campaignTemplateProblem('x'.repeat(901)), 'too_long');
});

Deno.test('اسم القالب عند ميتا: ثابت للنص نفسه، ويتغير بتغيّره', () => {
  const t = 'cb89a1b2-0000-4000-8000-000000000000';
  const a = campaignMetaName(t, READY.offer);
  assertEquals(a, campaignMetaName(t, READY.offer + '\n\n\n'));
  assertNotEquals(a, campaignMetaName(t, READY.eid));
  assertEquals(/^mk_cb89a1b2_[a-z0-9]{7}$/.test(a), true, a);
});
