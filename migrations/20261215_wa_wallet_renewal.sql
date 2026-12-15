-- تجديد باقات محفظة رسائل واتساب حسب نوع الاشتراك (الخطة §7 في
-- docs/specs/oil_card_text_custom_plan_ar.md).
--
-- 1) الكمية: أقل شيء 1000 رسالة، وتزيد 50 كل مرة، حتى 20000.
-- 2) الطلب: السعر يُحسب على الخادم دائماً (لا يُؤخذ من الجهاز)، والكمية تُفحص.
-- 3) السنوي: كل شهر تُشحن كمية الاشتراك تلقائياً حتى 12 شحنة، ويُعوَّض أي شهر فائت.
-- 4) الانتهاء: الدفعات المنتهية تُغلق، والرصيد يُعاد حسابه من الدفعات الحية
--    (لا طرح ثانٍ: wa_wallet_debit_one يصفّر الرصيد أصلاً حين لا تبقى دفعة حية).
-- 5) تذكير قبل انتهاء الباقة الشهرية بثلاثة أيام، وإشعار عند كل شحنة سنوية.
-- 6) مهمة دورية كل ساعة.

update public.wa_message_platform_settings
set min_qty = 1000,
    step_qty = 50,
    max_qty = 20000,
    updated_at = now(),
    updated_by = 'migration_20261215_wa_wallet_renewal'
where id = 1;

-- ── الطلب: فحص الكمية وحساب السعر على الخادم ──
create or replace function public.wa_pack_order_price()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  s public.wa_message_platform_settings%rowtype;
  v_monthly bigint;
begin
  select * into s from public.wa_message_platform_settings where id = 1;
  if new.qty < s.min_qty or new.qty > s.max_qty
     or ((new.qty - s.min_qty) % greatest(s.step_qty, 1)) <> 0 then
    raise exception 'wa_pack_invalid_qty'
      using detail = format('qty=%s min=%s step=%s max=%s', new.qty, s.min_qty, s.step_qty, s.max_qty);
  end if;
  v_monthly := (new.qty::bigint * s.unit_price_iqd_x100) / 100;
  new.amount_iqd := case
    when new.billing_cycle = 'annual'
      then v_monthly * (12 - least(greatest(s.annual_free_months, 0), 11))
    else v_monthly
  end;
  return new;
end;
$$;

drop trigger if exists wa_pack_order_price on public.wa_message_pack_orders;
create trigger wa_pack_order_price
before insert on public.wa_message_pack_orders
for each row execute function public.wa_pack_order_price();

-- ── السنوي: شحن الأشهر المستحقة ──
create or replace function public.wa_wallet_credit_due_subscriptions()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  v_n integer := 0;
  v_month integer;
  v_lot uuid;
begin
  for r in
    select *
    from public.wa_message_subscriptions
    where status = 'active'
      and next_credit_at is not null
      and next_credit_at <= now()
    for update skip locked
  loop
    v_month := r.months_credited;
    -- يعوّض كل شهر فائت، حتى 12 شحنة.
    while v_month < 12 and r.starts_at + make_interval(months => v_month) <= now() loop
      v_month := v_month + 1;
      v_lot := public.wa_wallet_credit_lot(
        r.tenant_user_id, r.qty, 'annual', 'subscription_credit',
        'system:subscription_renewal', r.id, null,
        'sub_credit:' || r.id || ':' || v_month);
      if v_lot is not null then
        v_n := v_n + 1;
        begin
          perform public.notify_insert(
            r.tenant_user_id, 1, 'naboo_account', 'wa_wallet_credit', 'normal',
            'أُضيفت ' || r.qty || ' رسالة لرصيد واتساب',
            'شحنة الشهر ' || v_month || ' من 12 في اشتراكك السنوي. صالحة 30 يوماً.',
            'wa_wallet', r.id::text, 'owner', null,
            'wa_sub_credit:' || r.id || ':' || v_month);
        exception when others then
          null; -- الإشعار لا يوقف الشحن
        end;
      end if;
    end loop;

    update public.wa_message_subscriptions
    set months_credited = v_month,
        next_credit_at = case when v_month >= 12 then null
                              else r.starts_at + make_interval(months => v_month) end,
        status = case when v_month >= 12 then 'completed' else status end
    where id = r.id;
  end loop;
  return v_n;
end;
$$;

-- ── الانتهاء: إغلاق الدفعات المنتهية وإعادة حساب الرصيد ──
create or replace function public.wa_wallet_expire_lots()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  v_n integer := 0;
  v_tenants uuid[] := '{}';
begin
  for r in
    select id, tenant_user_id, messages_remaining
    from public.wa_message_lots
    where status = 'active'
      and expires_at <= now()
    for update skip locked
  loop
    update public.wa_message_lots
    set status = 'expired', messages_remaining = 0
    where id = r.id;

    if r.messages_remaining > 0 then
      insert into public.wa_message_ledger (tenant_user_id, lot_id, delta, reason, meta)
      values (r.tenant_user_id, r.id, -r.messages_remaining, 'expire',
              jsonb_build_object('expired_remaining', r.messages_remaining));
    end if;
    v_tenants := array_append(v_tenants, r.tenant_user_id);
    v_n := v_n + 1;
  end loop;

  -- الرصيد = ما بقي في الدفعات الحية. لا يُطرح مرة ثانية ما صُفّر سابقاً.
  update public.wa_message_wallet w
  set balance = coalesce((
        select sum(l.messages_remaining)
        from public.wa_message_lots l
        where l.tenant_user_id = w.tenant_user_id
          and l.status = 'active'
          and l.expires_at > now()), 0),
      updated_at = now()
  where w.tenant_user_id = any(v_tenants);

  return v_n;
end;
$$;

-- ── تذكير قبل انتهاء الباقة (شهري أو آخر شحنة سنوية) ──
create or replace function public.wa_wallet_notify_expiring()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  v_n integer := 0;
begin
  for r in
    select distinct on (l.tenant_user_id)
           l.id, l.tenant_user_id, l.expires_at, w.balance
    from public.wa_message_lots l
    join public.wa_message_wallet w using (tenant_user_id)
    where l.status = 'active'
      and l.messages_remaining > 0
      and l.expires_at > now()
      and l.expires_at <= now() + interval '3 days'
      -- لا دفعة أحدث تبقى بعدها، ولا اشتراك سنوي سيشحن قبلها.
      and not exists (
        select 1 from public.wa_message_lots l2
        where l2.tenant_user_id = l.tenant_user_id
          and l2.status = 'active' and l2.messages_remaining > 0
          and l2.expires_at > l.expires_at + interval '1 day')
      and not exists (
        select 1 from public.wa_message_subscriptions s
        where s.tenant_user_id = l.tenant_user_id
          and s.status = 'active'
          and s.next_credit_at is not null
          and s.next_credit_at <= l.expires_at)
    order by l.tenant_user_id, l.expires_at desc
  loop
    begin
      perform public.notify_insert(
        r.tenant_user_id, 1, 'naboo_account', 'wa_wallet_expiring', 'high',
        'باقة رسائل واتساب تنتهي قريباً',
        'يبقى ' || r.balance || ' رسالة تنتهي يوم ' ||
          to_char(r.expires_at at time zone 'Asia/Baghdad', 'DD/MM') ||
          '. جدّد الباقة حتى لا تتوقف رسائل الزبائن.',
        'wa_wallet', r.id::text, 'owner', null,
        'wa_lot_expiring:' || r.id);
      v_n := v_n + 1;
    exception when others then
      null;
    end;
  end loop;
  return v_n;
end;
$$;

create or replace function public.wa_wallet_renewal_tick()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_credited integer;
  v_expired integer;
  v_notified integer;
begin
  v_credited := public.wa_wallet_credit_due_subscriptions();
  v_expired := public.wa_wallet_expire_lots();
  v_notified := public.wa_wallet_notify_expiring();
  return jsonb_build_object('credited', v_credited, 'expired', v_expired, 'notified', v_notified);
end;
$$;

revoke all on function public.wa_wallet_credit_due_subscriptions() from public, anon, authenticated;
revoke all on function public.wa_wallet_expire_lots() from public, anon, authenticated;
revoke all on function public.wa_wallet_notify_expiring() from public, anon, authenticated;
revoke all on function public.wa_wallet_renewal_tick() from public, anon, authenticated;

select cron.unschedule('wa-wallet-renewal')
where exists (select 1 from cron.job where jobname = 'wa-wallet-renewal');
select cron.schedule('wa-wallet-renewal', '7 * * * *', $$ select public.wa_wallet_renewal_tick(); $$);
