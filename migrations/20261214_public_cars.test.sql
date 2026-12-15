/*
  اختبار 20261214_public_cars.sql — داخل معاملة تتراجع، فلا يترك بيانات.
  يحاكي حسابين مسجّلين وزائراً بلا حساب، وجهازين في المحل نفسه بلا إنترنت.
*/
begin;

do $test$
declare
  t1 uuid := gen_random_uuid();
  t2 uuid := gen_random_uuid();
  tok_a text := 'CarTokenDeviceA0000001';
  tok_b text := 'CarTokenDeviceB0000002';
  tok_c text := 'CarTokenAfterRevoke003';
  car text := 'veh-1-12345بصرة';
  snap jsonb := '{"v":1,"car":{"name":"كامري"},"plate":"بصرة 12•••5",'
                '"next":{"km":95000},"visits":[{"km":90000}],'
                '"store":{"name":"مركز البصرة"}}';
  v jsonb;
  r text;
  n int;
  failed boolean;
begin
  -- 1) الجهاز (أ) يطبع أول ملصق ويرفع السجل: رمزه هو الساري.
  perform set_config('request.jwt.claims', json_build_object('sub', t1, 'role', 'authenticated')::text, true);
  r := public.car_publish(tok_a, 1, car, snap);
  if r <> tok_a then raise exception 'TEST_FAIL first token %', r; end if;

  -- 2) القراءة العامة بالرمز: النسخة فقط، بلا مالك ولا معرّف السيارة.
  v := public.car_public_get(tok_a);
  if v->'car'->>'name' <> 'كامري' or v ? 'owner_uid' or v ? 'vehicle_gid'
     or v::text like '%veh-1-%' then
    raise exception 'TEST_FAIL public get %', v;
  end if;

  -- 3) رمز خاطئ أو قصير أو غير موجود لا يُرجع شيئاً.
  if public.car_public_get('short') is not null
     or public.car_public_get('ZZZZZZZZZZZZZZZZZZZZZZ') is not null
     or public.car_public_get('x'' or 1=1 --') is not null then
    raise exception 'TEST_FAIL bad token';
  end if;

  -- 4) الجهاز (ب) طبع رمزاً آخر للسيارة نفسها وهو بلا إنترنت: يُقبل،
  --    ويُرجع له الرمز الأقدم ليطبعه من الآن، والرمزان يفتحان السجل نفسه.
  r := public.car_publish(tok_b, 1, car, snap || '{"next":{"km":96000}}');
  if r <> tok_a then raise exception 'TEST_FAIL converge %', r; end if;
  if (public.car_public_get(tok_a)->'next'->>'km') <> '96000'
     or (public.car_public_get(tok_b)->'next'->>'km') <> '96000' then
    raise exception 'TEST_FAIL both tokens same record';
  end if;

  -- 5) داخل المحل: الرمز يعرّف السيارة، وللسيارة ملصق ساري.
  if public.car_owner_lookup(tok_b) <> car then raise exception 'TEST_FAIL lookup'; end if;
  if public.car_token_for_vehicle(car) <> tok_a then raise exception 'TEST_FAIL has sticker'; end if;
  if public.car_token_for_vehicle('veh-1-other') is not null then
    raise exception 'TEST_FAIL no sticker';
  end if;

  -- 6) نسخة فيها بيانات زبون تُرفض.
  failed := false;
  begin
    perform public.car_publish(tok_a, 1, car, snap || '{"customer":{"phone":"0780"}}');
  exception when others then failed := sqlerrm like 'CAR_SNAPSHOT_KEY%';
  end;
  if not failed then raise exception 'TEST_FAIL snapshot key'; end if;

  -- 7) رمز سيارة لا ينقل لسيارة أخرى.
  failed := false;
  begin
    perform public.car_publish(tok_a, 1, 'veh-1-99999', snap);
  exception when others then failed := sqlerrm = 'CAR_TOKEN_TAKEN';
  end;
  if not failed then raise exception 'TEST_FAIL token moved'; end if;

  -- 8) الحساب الثاني لا يكتب فوق رمز الأول، ولا يعرف سيارته، ولا يبطلها.
  perform set_config('request.jwt.claims', json_build_object('sub', t2, 'role', 'authenticated')::text, true);
  failed := false;
  begin
    perform public.car_publish(tok_a, 1, car, '{"car":{"name":"مزوّر"}}');
  exception when others then failed := sqlerrm = 'CAR_TOKEN_TAKEN';
  end;
  if not failed then raise exception 'TEST_FAIL token takeover'; end if;
  if public.car_owner_lookup(tok_a) is not null
     or public.car_token_for_vehicle(car) is not null then
    raise exception 'TEST_FAIL foreign lookup';
  end if;
  n := public.car_revoke(car);
  if n <> 0 or public.car_public_get(tok_a) ? 'state' then
    raise exception 'TEST_FAIL foreign revoke';
  end if;
  -- السيارة نفسها (اللوحة نفسها) في محل آخر سجل مستقل.
  r := public.car_publish('OtherShopToken00000001', 1, car, '{"car":{"name":"محل آخر"}}');
  if public.car_public_get(tok_a)->'car'->>'name' <> 'كامري' then
    raise exception 'TEST_FAIL shops mixed';
  end if;

  -- 9) «رمز جديد» عند بيع السيارة: الرموز القديمة لا تُظهر السجل للعامة،
  --    وتبقى تفتح السيارة داخل المحل؛ أول رمز بعدها يصير الساري.
  perform set_config('request.jwt.claims', json_build_object('sub', t1, 'role', 'authenticated')::text, true);
  n := public.car_revoke(car);
  if n <> 2 then raise exception 'TEST_FAIL revoke count %', n; end if;
  v := public.car_public_get(tok_a);
  if v <> '{"state":"revoked"}'::jsonb then raise exception 'TEST_FAIL revoked shows data %', v; end if;
  if public.car_owner_lookup(tok_a) <> car then raise exception 'TEST_FAIL revoked lookup'; end if;
  if public.car_token_for_vehicle(car) is not null then raise exception 'TEST_FAIL revoked active'; end if;
  -- جهاز قديم ما زال يرفع برمز مُبطل: يُحدَّث السجل ويُرجع null (اصنع رمزاً جديداً).
  r := public.car_publish(tok_b, 1, car, snap);
  if r is not null then raise exception 'TEST_FAIL revoked publish returns %', r; end if;
  r := public.car_publish(tok_c, 1, car, snap);
  if r <> tok_c then raise exception 'TEST_FAIL new token %', r; end if;
  if public.car_public_get(tok_c)->'car'->>'name' <> 'كامري' then
    raise exception 'TEST_FAIL new token record';
  end if;

  -- 10) بلا حساب: لا رفع ولا إبطال.
  perform set_config('request.jwt.claims', '', true);
  failed := false;
  begin
    perform public.car_publish('QqQqQqQqQqQqQqQqQqQqQq', 1, 'veh-1-1', '{}'::jsonb);
  exception when others then failed := sqlerrm = 'CAR_UNAUTHENTICATED';
  end;
  if not failed then raise exception 'TEST_FAIL anon publish'; end if;

  -- 11) الصلاحيات: الزائر لا يقرأ الجدولين ولا يرفع ولا يصل للدالة الداخلية.
  if has_table_privilege('anon', 'public.public_cars', 'select')
     or has_table_privilege('anon', 'public.public_car_tokens', 'select')
     or has_table_privilege('authenticated', 'public.public_car_tokens', 'select')
     or has_function_privilege('anon', 'public.car_publish(text, integer, text, jsonb)', 'execute')
     or has_function_privilege('anon', 'public.car_revoke(text)', 'execute')
     or has_function_privilege('authenticated', 'public._car_active_token(uuid, text)', 'execute')
     or not has_function_privilege('anon', 'public.car_public_get(text)', 'execute') then
    raise exception 'TEST_FAIL privileges';
  end if;

  raise notice 'public_cars: all tests passed';
end
$test$;

rollback;
