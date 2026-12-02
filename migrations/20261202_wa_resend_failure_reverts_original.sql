-- إعادة إرسال بطاقة من «لم يتم الإرسال» تسوّي السجل الأصلي إلى sent لحظة
-- قبول Meta الأولي. لكن Meta قد ترجع فشلاً بعد ثوانٍ عبر الـ webhook
-- (مثل 131042 مشكلة دفع)، فيبقى الأصل «أُرسلت» والزبون لم يستلم شيئاً،
-- ويختفي من قائمة الفاشلة فلا يعيده أحد.
--
-- هذا المشغّل: عندما يصير سجل إعادة الإرسال failed وفيه
-- card_payload.original_log_id، يرجع الأصل إلى failed بنفس الخطأ،
-- بشرط أن الأصل سُوّي بإعادة الإرسال (status = sent بلا provider_message_id).

create or replace function public.wa_log_resend_failure_reverts_original()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_orig uuid;
begin
  if new.status is distinct from 'failed' or old.status = 'failed' then
    return new;
  end if;
  begin
    v_orig := nullif(trim(new.card_payload->>'original_log_id'), '')::uuid;
  exception when others then
    return new;
  end;
  if v_orig is null or v_orig = new.id then
    return new;
  end if;

  update public.whatsapp_message_logs o
  set status = 'failed',
      error = new.error
  where o.id = v_orig
    and o.tenant_user_id = new.tenant_user_id
    and o.status = 'sent'
    and o.provider_message_id is null;

  return new;
end;
$$;

revoke all on function public.wa_log_resend_failure_reverts_original() from public, anon, authenticated;

drop trigger if exists wa_log_resend_failure_reverts_original on public.whatsapp_message_logs;
create trigger wa_log_resend_failure_reverts_original
after update of status on public.whatsapp_message_logs
for each row
when (new.status = 'failed' and old.status is distinct from 'failed')
execute function public.wa_log_resend_failure_reverts_original();
