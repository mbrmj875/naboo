-- نص صاحب المحل الخاص لرسائل واتساب التلقائية (بطاقة الغيار، تذكير الدين).
-- الخطة §8 البند 2 في docs/specs/oil_card_text_custom_plan_ar.md.
-- الكتابة من البوابة فقط (submit_custom_text)؛ التطبيق يقرأ صفه.

create table if not exists public.wa_custom_texts (
  tenant_user_id uuid not null references auth.users (id) on delete cascade,
  kind text not null check (kind in ('oil_card', 'debt')),
  body_ar text not null check (length(body_ar) between 1 and 900),
  -- اسم القالب عند ميتا للنص الحالي (null لربط QR).
  meta_name text,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'paused', 'disabled', 'local')),
  last_error text,
  -- آخر نص اعتمده واتساب: يبقى يُرسل حتى يُعتمد النص الجديد.
  approved_body_ar text,
  approved_meta_name text,
  approved_at timestamptz,
  -- false = الرجوع للرسالة الجاهزة مع إبقاء النص محفوظاً.
  enabled boolean not null default true,
  updated_at timestamptz not null default now(),
  primary key (tenant_user_id, kind)
);

alter table public.wa_custom_texts enable row level security;

drop policy if exists wa_custom_texts_select_own on public.wa_custom_texts;
create policy wa_custom_texts_select_own on public.wa_custom_texts
  for select to authenticated using (tenant_user_id = (select auth.uid()));

revoke all on public.wa_custom_texts from anon;
revoke insert, update, delete, truncate, references, trigger on public.wa_custom_texts from authenticated;
grant select on public.wa_custom_texts to authenticated;
