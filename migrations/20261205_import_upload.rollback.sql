-- تراجع 20261205_import_upload.sql. ملفات الحاوية تُحذف من لوحة التخزين قبل
-- حذف الحاوية نفسها (الحذف المباشر من storage.objects ممنوع).
begin;
do $$
begin
  perform cron.unschedule(jobid) from cron.job where jobname = 'import-upload-sweep';
end $$;
delete from public.ops_edge_cron_config where key = 'import_upload_sweep_url';
drop policy if exists "import uploads: one-time write by code" on storage.objects;
drop policy if exists "import uploads: owner reads" on storage.objects;
drop policy if exists "import uploads: owner deletes" on storage.objects;
drop function if exists public.import_upload_consume(text);
drop function if exists public.import_upload_status(text);
drop function if exists public.import_upload_done(text, text);
drop function if exists public.import_upload_create();
drop function if exists public.import_upload_is_mine(text);
drop function if exists public.import_upload_can_write(text);
drop table if exists public.import_upload_codes;
drop function if exists public.import_report_rejects(text, text, int, jsonb);
drop table if exists public.import_reject_stats;
commit;
