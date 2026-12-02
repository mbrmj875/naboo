-- ق3: التعلّم من بطاقات المحلات كل ليلة 02:40 بتوقيت بغداد (23:40 UTC)، فقط إن وُجدت بطاقات لم تُفهم بعد.
select cron.unschedule('assistant-learn-field') where exists (select 1 from cron.job where jobname = 'assistant-learn-field');
select cron.schedule(
  'assistant-learn-field',
  '40 23 * * *',
  $$
    select net.http_post(
      url := (select value from public.ops_edge_cron_config where key = 'assistant_learn_url'),
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'Authorization', 'Bearer ' || (select value from public.ops_edge_cron_config where key = 'cron_bearer')
      ),
      body := '{"op":"learn_field"}'::jsonb,
      timeout_milliseconds := 120000
    )
    where exists (select 1 from public.assistant_field_facts where learned_at is null);
  $$
);
