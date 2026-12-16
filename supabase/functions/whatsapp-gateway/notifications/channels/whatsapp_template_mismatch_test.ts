import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { templateMismatch } from './whatsapp.ts';

Deno.test('قالب أوقفته ميتا أو عطّلته بعد الموافقة → ننتقل للبديل', () => {
  assertEquals(templateMismatch('meta_error 132015: Template is paused'), true);
  assertEquals(templateMismatch('(#132016) Template is disabled'), true);
  assertEquals(templateMismatch('132001 template name does not exist'), true);
});

Deno.test('أخطاء الرصيد والرقم لا تُعامل كقالب لا يصلح', () => {
  assertEquals(templateMismatch('131042 payment issue'), false);
  assertEquals(templateMismatch('131026 message undeliverable'), false);
  assertEquals(templateMismatch(''), false);
});
