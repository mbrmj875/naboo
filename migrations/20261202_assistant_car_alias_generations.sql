-- أسماء السيارات الدارجة لكل جيل (docs/specs/car_names_review_ar.md).
alter table public.assistant_car_aliases
  add column if not exists year_from int,
  add column if not exists year_to int,
  add column if not exists engine text,
  add column if not exists status text not null default 'approved';
do $$ begin
  alter table public.assistant_car_aliases add constraint assistant_car_aliases_status_chk check (status in ('approved','review'));
exception when duplicate_object then null; end $$;
comment on column public.assistant_car_aliases.status is 'approved = يستعمله المساعد. review = اسم جيل دارج ينتظر موافقة صاحب المشروع.';
