drop trigger if exists assistant_field_fact on public.whatsapp_oil_card_pdf_jobs;
drop function if exists public.assistant_field_fact_trg();
drop function if exists public.assistant_field_fact_from_card(uuid, text, jsonb, timestamptz);
drop function if exists public.assistant_norm_visc(text);
drop function if exists public.assistant_norm_engine(text);
drop table if exists public.assistant_field_facts;
drop function if exists public.assistant_latin_digits(text);
