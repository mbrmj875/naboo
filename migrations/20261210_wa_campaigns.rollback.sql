/*
  رجوع 20261210_wa_campaigns.sql — يحذف الرسائل الجماعية كلها (الحملات وسجل مستلميها والقوالب).
  حركات المحفظة (wa_message_ledger) تبقى كما هي: ما خُصم أو أُعيد لا يُمس.
*/
begin;
drop function if exists public.wa_campaign_settle_extra();
drop function if exists public.wa_campaign_charge_extra(uuid);
drop function if exists public.wa_campaign_mark(uuid, text, uuid, text);
drop function if exists public.wa_campaign_claim_batch(integer, timestamptz);
drop function if exists public.wa_campaign_refresh(uuid);
drop function if exists public.wa_campaign_resume(uuid);
drop function if exists public.wa_campaign_cancel(uuid);
drop function if exists public.wa_campaign_create(uuid, jsonb, jsonb, text);
drop function if exists public.wa_campaign_template_archive(uuid);
drop function if exists public.wa_campaign_template_save(uuid, text, text, text);
drop function if exists public.wa_campaign_car_list();
drop function if exists public.wa_campaign_audience_preview(jsonb, integer, integer);
drop function if exists public.wa_campaign_audience_rows(uuid, jsonb);
drop function if exists public.wa_campaign_own_number(uuid);
drop table if exists public.wa_campaign_recipients;
drop table if exists public.wa_campaigns;
drop table if exists public.wa_campaign_templates;
drop table if exists public.wa_campaign_ready_catalog;
drop function if exists public.wa_campaign_car_key(text);
commit;
