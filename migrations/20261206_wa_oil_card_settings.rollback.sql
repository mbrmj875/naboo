drop trigger if exists tenant_wa_templates_stamp_dates on public.tenant_whatsapp_templates;
drop function if exists public.tenant_wa_templates_stamp_dates();
alter table public.tenant_whatsapp_templates
  drop column if exists submitted_at,
  drop column if exists approved_at,
  drop column if exists rejected_at,
  drop column if exists body_text;
drop table if exists public.wa_oil_card_settings;
