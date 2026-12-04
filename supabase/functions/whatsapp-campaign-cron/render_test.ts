import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { renderCampaignBody } from './render.ts';

Deno.test('نص الرسالة الجماعية بالقيم الحقيقية والبدائل', () => {
  const t = 'مرحباً {الاسم}،\nعندنا عرض خاص لك في {المحل}:\n{العرض}\nننتظر زيارتك.';
  assertEquals(
    renderCampaignBody(t, { customer: 'علي', shop: 'مركز الأمل', offer: 'خصم 10%' }),
    'مرحباً علي،\nعندنا عرض خاص لك في مركز الأمل:\nخصم 10%\nننتظر زيارتك.',
  );
  assertEquals(
    renderCampaignBody('أهلاً {الاسم} سيارتك {السيارة} عند {المحل}.', {}),
    'أهلاً زبوننا العزيز سيارتك سيارتك عند المحل.',
  );
});
