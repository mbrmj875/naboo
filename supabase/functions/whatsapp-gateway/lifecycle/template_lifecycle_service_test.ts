// إعادة رفع القوالب لا تُنزل قالباً معتمداً إلى «بانتظار» (المركز الألماني
// 2026-12-15)، وإيقاف ميتا #80008 يُعرف من رسالة الخطأ.
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { isMetaRateLimited, nextTemplateStatus } from './template_lifecycle_service.ts';

Deno.test('فشل الرفع مع تعذّر السؤال يبقي المعتمد معتمداً', () => {
  assertEquals(
    nextTemplateStatus({ previous: 'approved', ensuredOk: false, remoteOk: false, remoteStatus: 'unknown' }),
    'approved',
  );
});

Deno.test('جواب ميتا الصريح هو الحكم', () => {
  assertEquals(
    nextTemplateStatus({ previous: 'approved', ensuredOk: true, ensuredStatus: 'pending', remoteOk: true, remoteStatus: 'rejected' }),
    'rejected',
  );
  assertEquals(
    nextTemplateStatus({ previous: 'pending', ensuredOk: false, remoteOk: true, remoteStatus: 'approved' }),
    'approved',
  );
});

Deno.test('قالب جديد فشل رفعه يبقى بانتظار', () => {
  assertEquals(nextTemplateStatus({ previous: null, ensuredOk: false, remoteOk: false }), 'pending');
});

Deno.test('معرفة إيقاف ميتا', () => {
  assertEquals(
    isMetaRateLimited('(#80008) There have been too many calls to this WhatsApp Business account.'),
    true,
  );
  assertEquals(isMetaRateLimited('graph_error'), false);
  assertEquals(isMetaRateLimited(null), false);
});
