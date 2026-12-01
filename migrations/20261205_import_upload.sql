-- خطة الاستيراد، المرحلة 5: رفع ملف من الكمبيوتر إلى الهاتف برمز QR.
--
-- 1) التطبيق (مسجّل الدخول) يطلب رمزاً: import_upload_create() ← 8 أحرف،
--    صالح 15 دقيقة، لمرة واحدة.
-- 2) صفحة naboo.fun/u (بلا دخول) ترفع الملف إلى الحاوية الخاصة
--    import-uploads/<الرمز>/file.<ext> بالمفتاح العام. سياسة الكتابة تقبل
--    الرفع فقط إن كان الرمز صالحاً ولم يُرفع عليه شيء بعد.
-- 3) الصفحة تؤكد بـ import_upload_done(الرمز، الاسم) فيُغلق الرمز.
-- 4) التطبيق يسأل import_upload_status كل ثانيتين، ثم ينزّل الملف (القراءة
--    لصاحب الرمز فقط)، ويحذفه، ويستدعي import_upload_consume.
-- 5) ما بقي يحذفه import-upload-sweep كل ساعة (لا يعمل إلا إن وُجد ما يُحذف)،
--    فلا يبقى ملف أكثر من 24 ساعة.
--
-- لا يُحفظ شيء من محتوى الملف خارج الحاوية، والحاوية خاصة.

begin;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('import-uploads', 'import-uploads', false, 26214400, null)
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit;

create table if not exists public.import_upload_codes (
  code text primary key check (code ~ '^[A-HJ-NP-Z2-9]{8}$'),
  user_id uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '15 minutes',
  uploaded_at timestamptz,
  file_name text check (file_name is null or length(file_name) <= 200),
  consumed_at timestamptz
);

create index if not exists import_upload_codes_user_idx
  on public.import_upload_codes (user_id, created_at desc);

alter table public.import_upload_codes enable row level security;
-- لا سياسات: الوصول عبر الدوال فقط.
revoke all on table public.import_upload_codes from anon, authenticated;

-- ── دوال تستعملها سياسات الحاوية ──

create or replace function public.import_upload_can_write(p_code text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
           select 1
             from public.import_upload_codes c
            where c.code = p_code
              and c.expires_at > now()
              and c.uploaded_at is null
              and c.consumed_at is null
         )
     and not exists (
           select 1
             from storage.objects o
            where o.bucket_id = 'import-uploads'
              and o.name like p_code || '/%'
         );
$$;

create or replace function public.import_upload_is_mine(p_code text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.import_upload_codes c
     where c.code = p_code
       and c.user_id = auth.uid()
  );
$$;

revoke all on function public.import_upload_can_write(text) from public;
revoke all on function public.import_upload_is_mine(text) from public;
grant execute on function public.import_upload_can_write(text) to anon, authenticated;
grant execute on function public.import_upload_is_mine(text) to authenticated;

drop policy if exists "import uploads: one-time write by code" on storage.objects;
create policy "import uploads: one-time write by code"
on storage.objects for insert
to anon, authenticated
with check (
  bucket_id = 'import-uploads'
  and name ~* '^[A-HJ-NP-Z2-9]{8}/file\.(xlsx|xlsm|xls|csv|tsv|txt|db|sqlite|sqlite3)$'
  and public.import_upload_can_write(split_part(name, '/', 1))
);

drop policy if exists "import uploads: owner reads" on storage.objects;
create policy "import uploads: owner reads"
on storage.objects for select
to authenticated
using (
  bucket_id = 'import-uploads'
  and public.import_upload_is_mine(split_part(name, '/', 1))
);

drop policy if exists "import uploads: owner deletes" on storage.objects;
create policy "import uploads: owner deletes"
on storage.objects for delete
to authenticated
using (
  bucket_id = 'import-uploads'
  and public.import_upload_is_mine(split_part(name, '/', 1))
);

-- ── الدوال ──

-- رمز جديد لصاحب الحساب. 10 رموز في الساعة على الأكثر.
create or replace function public.import_upload_create()
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_bytes bytea;
  v_code text;
  v_row public.import_upload_codes%rowtype;
  i int;
  tries int := 0;
begin
  if v_uid is null then
    raise exception 'not_authenticated' using errcode = '28000';
  end if;
  if (select count(*) from public.import_upload_codes
       where user_id = v_uid and created_at > now() - interval '1 hour') >= 10 then
    return jsonb_build_object('error', 'rate');
  end if;
  loop
    tries := tries + 1;
    v_bytes := extensions.gen_random_bytes(8);
    v_code := '';
    for i in 0..7 loop
      v_code := v_code || substr(v_alphabet, (get_byte(v_bytes, i) % 32) + 1, 1);
    end loop;
    begin
      insert into public.import_upload_codes (code, user_id)
      values (v_code, v_uid)
      returning * into v_row;
      exit;
    exception when unique_violation then
      if tries >= 5 then raise; end if;
    end;
  end loop;
  return jsonb_build_object('code', v_row.code, 'expires_at', v_row.expires_at);
end;
$$;

-- الصفحة تؤكد الرفع. لمرة واحدة: بعدها لا يُقبل رفع ولا تأكيد.
create or replace function public.import_upload_done(p_code text, p_name text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_row public.import_upload_codes%rowtype;
  v_name text := left(regexp_replace(coalesce(p_name, ''), '[\x00-\x1f/\\]', '', 'g'), 200);
begin
  select * into v_row
    from public.import_upload_codes
   where code = upper(coalesce(p_code, ''))
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  if v_row.uploaded_at is not null or v_row.consumed_at is not null then
    return jsonb_build_object('ok', false, 'error', 'used');
  end if;
  if v_row.expires_at <= now() then
    return jsonb_build_object('ok', false, 'error', 'expired');
  end if;
  if not exists (
    select 1 from storage.objects o
     where o.bucket_id = 'import-uploads' and o.name like v_row.code || '/%'
  ) then
    return jsonb_build_object('ok', false, 'error', 'no_file');
  end if;
  update public.import_upload_codes
     set uploaded_at = now(),
         file_name = nullif(v_name, '')
   where code = v_row.code;
  return jsonb_build_object('ok', true);
end;
$$;

-- التطبيق يسأل عن حال رمزه.
create or replace function public.import_upload_status(p_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row public.import_upload_codes%rowtype;
  v_path text;
begin
  select * into v_row
    from public.import_upload_codes
   where code = p_code and user_id = auth.uid();
  if not found then
    return jsonb_build_object('state', 'not_found');
  end if;
  if v_row.consumed_at is not null then
    return jsonb_build_object('state', 'consumed');
  end if;
  if v_row.uploaded_at is not null then
    select o.name into v_path
      from storage.objects o
     where o.bucket_id = 'import-uploads' and o.name like v_row.code || '/%'
     limit 1;
    if v_path is null then
      return jsonb_build_object('state', 'consumed');
    end if;
    return jsonb_build_object(
      'state', 'ready',
      'path', v_path,
      'file_name', coalesce(v_row.file_name, split_part(v_path, '/', 2))
    );
  end if;
  if v_row.expires_at <= now() then
    return jsonb_build_object('state', 'expired');
  end if;
  return jsonb_build_object('state', 'waiting', 'expires_at', v_row.expires_at);
end;
$$;

create or replace function public.import_upload_consume(p_code text)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  update public.import_upload_codes
     set consumed_at = coalesce(consumed_at, now())
   where code = p_code and user_id = auth.uid();
$$;

revoke all on function public.import_upload_create() from public;
revoke all on function public.import_upload_done(text, text) from public;
revoke all on function public.import_upload_status(text) from public;
revoke all on function public.import_upload_consume(text) from public;
grant execute on function public.import_upload_create() to authenticated;
grant execute on function public.import_upload_done(text, text) to anon, authenticated;
grant execute on function public.import_upload_status(text) to authenticated;
grant execute on function public.import_upload_consume(text) to authenticated;

-- ── المرحلة 6: أسباب رفض الأسطر ──
-- رموز الأسباب وأعدادها فقط، مجمّعة يومياً بلا هوية الحساب ولا أي قيمة من الملف.

create table if not exists public.import_reject_stats (
  day date not null,
  entity text not null,
  file_kind text not null,
  reason text not null,
  rows_count bigint not null default 0,
  imports bigint not null default 0,
  primary key (day, entity, file_kind, reason)
);
alter table public.import_reject_stats enable row level security;
revoke all on table public.import_reject_stats from anon, authenticated;

create or replace function public.import_report_rejects(
  p_entity text,
  p_file_kind text,
  p_total int,
  p_reasons jsonb
)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_day date := (now() at time zone 'Asia/Baghdad')::date;
  v_key text;
  v_val jsonb;
  v_n int := 0;
begin
  if auth.uid() is null then return; end if;
  if p_entity not in ('product', 'customer', 'supplier', 'vehicle') then return; end if;
  if p_file_kind not in ('xlsx', 'csv', 'sqlite', 'paste') then return; end if;
  insert into public.import_reject_stats as s (day, entity, file_kind, reason, rows_count, imports)
  values (v_day, p_entity, p_file_kind, '_total', least(greatest(coalesce(p_total, 0), 0), 100000), 1)
  on conflict (day, entity, file_kind, reason)
  do update set rows_count = s.rows_count + excluded.rows_count, imports = s.imports + 1;
  if jsonb_typeof(p_reasons) <> 'object' then return; end if;
  for v_key, v_val in select * from jsonb_each(p_reasons) loop
    v_n := v_n + 1;
    exit when v_n > 20;
    continue when v_key !~ '^[a-zA-Z_]{1,40}$' or jsonb_typeof(v_val) <> 'number';
    insert into public.import_reject_stats as s (day, entity, file_kind, reason, rows_count, imports)
    values (v_day, p_entity, p_file_kind, v_key, least(greatest((v_val #>> '{}')::numeric, 0), 100000)::bigint, 1)
    on conflict (day, entity, file_kind, reason)
    do update set rows_count = s.rows_count + excluded.rows_count, imports = s.imports + 1;
  end loop;
end;
$$;

revoke all on function public.import_report_rejects(text, text, int, jsonb) from public;
grant execute on function public.import_report_rejects(text, text, int, jsonb) to authenticated;

-- ── الحذف التلقائي ──
-- حذف ملفات الحاوية يتم عبر واجهة التخزين لا SQL، فتتولاه import-upload-sweep.
-- المهمة لا تستدعيها إلا إن وُجد رمز مستهلك أو عمره 23 ساعة.

insert into public.ops_edge_cron_config (key, value)
values (
  'import_upload_sweep_url',
  'https://rkofqwcuvbzrnmelvxhz.supabase.co/functions/v1/import-upload-sweep'
)
on conflict (key) do update set value = excluded.value;

do $$
begin
  perform cron.unschedule(jobid) from cron.job where jobname = 'import-upload-sweep';
  perform cron.schedule(
    'import-upload-sweep',
    '17 * * * *',
    $cron$
    select net.http_post(
      url := (select value from public.ops_edge_cron_config where key = 'import_upload_sweep_url'),
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'Authorization', 'Bearer ' || (select value from public.ops_edge_cron_config where key = 'cron_bearer')
      ),
      body := '{"source":"pg_cron"}'::jsonb,
      timeout_milliseconds := 55000
    )
    where exists (
      select 1 from public.import_upload_codes
       where consumed_at is not null
          or created_at < now() - interval '23 hours'
    );
    $cron$
  );
end $$;

commit;
