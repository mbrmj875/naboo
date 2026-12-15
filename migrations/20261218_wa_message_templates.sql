-- قوالب المحل لكل نوع رسالة: جاهزة + يبنيها صاحب المحل (حتى 5 لكل نوع)،
-- كل واحد يمر بموافقة ميتا، والإرسال بما يختاره المالك فقط (لا انتقال تلقائي).
-- الخطة §10 في docs/specs/oil_card_text_custom_plan_ar.md.
-- يحل محل 20261217_wa_custom_texts (كان صفاً واحداً لكل نوع، والجدول فارغ).

drop table if exists public.wa_custom_texts cascade;

create table public.wa_custom_texts (
  id uuid primary key default gen_random_uuid(),
  tenant_user_id uuid not null references auth.users (id) on delete cascade,
  kind text not null check (kind in ('oil_card', 'debt', 'followup')),
  title text check (title is null or length(title) <= 40),
  body_ar text not null check (length(body_ar) between 1 and 900),
  -- اسم القالب عند ميتا. oil_fu_… = قالب التذكير القديم (نصه في wa_oil_followup_rules).
  meta_name text not null,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'paused', 'disabled')),
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_user_id, meta_name)
);

create index wa_custom_texts_tenant_kind on public.wa_custom_texts (tenant_user_id, kind, created_at);

-- القالب المستعمل لكل نوع. null أو لا صف = الجاهز.
create table public.wa_message_choice (
  tenant_user_id uuid not null references auth.users (id) on delete cascade,
  kind text not null check (kind in ('oil_card', 'debt', 'followup')),
  custom_text_id uuid references public.wa_custom_texts (id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (tenant_user_id, kind)
);

-- الحد: 5 قوالب لكل نوع (حد قوالب ميتا على الرقم المشترك).
create or replace function public.wa_custom_texts_limit()
returns trigger language plpgsql set search_path = public as $$
begin
  if (select count(*) from public.wa_custom_texts
      where tenant_user_id = new.tenant_user_id and kind = new.kind) >= 5 then
    raise exception 'wa_custom_texts_limit' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

create trigger wa_custom_texts_limit before insert on public.wa_custom_texts
  for each row execute function public.wa_custom_texts_limit();

-- القالب المختار يجب أن يكون للمحل نفسه ونوعه وموافقاً عليه.
create or replace function public.wa_message_choice_check()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.custom_text_id is not null and not exists (
    select 1 from public.wa_custom_texts c
    where c.id = new.custom_text_id and c.tenant_user_id = new.tenant_user_id
      and c.kind = new.kind and c.status = 'approved'
  ) then
    raise exception 'wa_message_choice_not_approved' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

create trigger wa_message_choice_check before insert or update on public.wa_message_choice
  for each row execute function public.wa_message_choice_check();

-- حالة ميتا تصل عبر الويب هوك إلى tenant_whatsapp_templates: نعكسها على القائمة.
create or replace function public.wa_custom_texts_sync_status()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from old.status
     and new.status in ('pending', 'approved', 'rejected', 'paused', 'disabled') then
    update public.wa_custom_texts
    set status = new.status,
        last_error = case when new.status = 'approved' then null else coalesce(new.last_error, last_error) end,
        updated_at = now()
    where tenant_user_id = new.tenant_user_id and meta_name = new.template_name
      and status is distinct from new.status;
  end if;
  return new;
end;
$$;

create trigger wa_custom_texts_sync_status after update of status on public.tenant_whatsapp_templates
  for each row execute function public.wa_custom_texts_sync_status();

-- إشعار المالك عند موافقة ميتا أو رفضها، ليختار القالب بنفسه.
create or replace function public.wa_custom_texts_notify()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_kind_ar text := case new.kind when 'oil_card' then 'بطاقة الغيار'
    when 'debt' then 'تذكير الدين' else 'تذكير الغيار' end;
begin
  if new.status is distinct from old.status and new.status in ('approved', 'rejected')
     and new.meta_name not like 'oil_fu\_%' then
    begin
      perform public.notify_insert(
        new.tenant_user_id, 1, 'naboo_account', 'wa_template_' || new.status,
        case when new.status = 'approved' then 'normal' else 'high' end,
        case when new.status = 'approved'
          then 'وافقت ميتا على قالب ' || v_kind_ar
          else 'رفضت ميتا قالب ' || v_kind_ar end,
        case when new.status = 'approved'
          then 'افتح قوالب ' || v_kind_ar || ' واختره ليبدأ الإرسال به. حتى ذلك يبقى القالب الحالي.'
          else 'يبقى القالب الحالي يُرسل. عدّل النص وأرسله من جديد.' end,
        'wa_templates', new.kind, 'owner', null,
        'wa_template:' || new.id || ':' || new.status);
    exception when others then
      null; -- الإشعار لا يوقف تحديث الحالة
    end;
  end if;
  return new;
end;
$$;

create trigger wa_custom_texts_notify after update of status on public.wa_custom_texts
  for each row execute function public.wa_custom_texts_notify();

revoke execute on function public.wa_custom_texts_limit() from public, anon, authenticated;
revoke execute on function public.wa_message_choice_check() from public, anon, authenticated;
revoke execute on function public.wa_custom_texts_sync_status() from public, anon, authenticated;
revoke execute on function public.wa_custom_texts_notify() from public, anon, authenticated;

alter table public.wa_custom_texts enable row level security;
alter table public.wa_message_choice enable row level security;

create policy wa_custom_texts_select_own on public.wa_custom_texts
  for select to authenticated using (tenant_user_id = (select auth.uid()));
create policy wa_message_choice_select_own on public.wa_message_choice
  for select to authenticated using (tenant_user_id = (select auth.uid()));

revoke all on public.wa_custom_texts, public.wa_message_choice from anon;
revoke insert, update, delete, truncate, references, trigger
  on public.wa_custom_texts, public.wa_message_choice from authenticated;
grant select on public.wa_custom_texts, public.wa_message_choice to authenticated;

-- تذكير الغيار: قالب كل محل الحالي (oil_fu_…) يصير أول قالب في قائمته ويبقى مختاراً.
insert into public.wa_custom_texts (tenant_user_id, kind, title, body_ar, meta_name, status, created_at)
select t.tenant_user_id, 'followup', 'قالبي الحالي', left(r.body_template, 900), t.template_name,
       case when t.status in ('pending', 'approved', 'rejected', 'paused', 'disabled')
            then t.status else 'pending' end,
       coalesce(t.updated_at, now())
from public.tenant_whatsapp_templates t
join public.wa_oil_followup_rules r on r.tenant_user_id = t.tenant_user_id
where t.template_key = 'oil_change_followup' and t.template_name like 'oil_fu\_%'
  and coalesce(trim(r.body_template), '') <> ''
on conflict (tenant_user_id, meta_name) do nothing;

insert into public.wa_message_choice (tenant_user_id, kind, custom_text_id)
select c.tenant_user_id, 'followup', c.id
from public.wa_custom_texts c
where c.kind = 'followup' and c.status = 'approved'
on conflict (tenant_user_id, kind) do nothing;
