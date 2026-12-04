/*
  ج2 — مهمة إرسال الرسائل الجماعية (whatsapp-campaign-cron).

  1) wa_campaign_hold: رسالة أُخذت للإرسال لكن المحل غير جاهز (انقطع الربط، نفد الرصيد،
     أُوقف الحساب): ترجع للطابور بلا احتساب محاولة، وتتوقف الحملة مؤقتاً بالسبب.
     صاحب المحل يكمل بـ wa_campaign_resume بعد الإصلاح. للمهمة الدورية فقط.
  2) مهمة pg_cron كل دقيقة، لا تستدعي الدالة إلا حين توجد حملة جارية أو قالب ينتظر ميتا
     (لا كلفة حين لا عمل)، بنفس رابط ومفتاح whatsapp_ops_cron_config.

  يعتمد على 20261210_wa_campaigns.sql. الرجوع: 20261211_wa_campaign_cron.rollback.sql.
*/
begin;

create or replace function public.wa_campaign_hold(p_recipient_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_r public.wa_campaign_recipients%rowtype;
begin
  select * into v_r from public.wa_campaign_recipients where id = p_recipient_id for update;
  if v_r.id is null or v_r.status <> 'sending' then return; end if;

  update public.wa_campaign_recipients
  set status = 'queued', attempts = greatest(attempts - 1, 0), claimed_at = null,
      error = left(coalesce(p_reason, 'held'), 80), updated_at = now()
  where id = v_r.id;

  update public.wa_campaigns
  set status = 'paused', pause_reason = left(coalesce(p_reason, 'held'), 40), updated_at = now()
  where id = v_r.campaign_id and status in ('queued', 'sending');

  perform public.wa_campaign_refresh(v_r.campaign_id);
end;
$function$;
revoke all on function public.wa_campaign_hold(uuid, text) from public, anon, authenticated;
grant execute on function public.wa_campaign_hold(uuid, text) to service_role;

insert into public.whatsapp_ops_cron_config (key, value)
select 'whatsapp_campaign_url',
       replace(value, '/whatsapp-oil-followup-cron', '/whatsapp-campaign-cron')
from public.whatsapp_ops_cron_config where key = 'whatsapp_oil_followup_url'
on conflict (key) do update set value = excluded.value;

insert into public.whatsapp_ops_cron_config (key, value)
select 'whatsapp_campaign_bearer', value
from public.whatsapp_ops_cron_config where key = 'whatsapp_oil_followup_bearer'
on conflict (key) do update set value = excluded.value;

select cron.unschedule('whatsapp-campaign')
where exists (select 1 from cron.job where jobname = 'whatsapp-campaign');

select cron.schedule('whatsapp-campaign', '* * * * *', $cron$
select net.http_post(
  url := (select value from public.whatsapp_ops_cron_config where key = 'whatsapp_campaign_url'),
  headers := jsonb_build_object(
    'Content-Type', 'application/json',
    'Authorization', 'Bearer ' || (select value from public.whatsapp_ops_cron_config where key = 'whatsapp_campaign_bearer')
  ),
  body := '{"source":"pg_cron"}'::jsonb
)
where exists (
  select 1 from public.wa_campaigns c where c.status in ('queued', 'sending')
) or exists (
  select 1 from public.wa_campaign_templates t
   where t.status = 'pending' and t.archived_at is null
) or exists (
  select 1 from public.wa_campaign_recipients r
   where r.extra_charged and not r.extra_refunded and r.status = 'sent'
     and r.sent_at > now() - interval '3 days'
     and exists (select 1 from public.whatsapp_message_logs l
                  where l.id = r.log_id and l.status in ('failed', 'rejected'))
);
$cron$);

commit;
