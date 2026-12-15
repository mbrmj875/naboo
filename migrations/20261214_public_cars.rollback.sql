-- تراجع 20261214_public_cars.sql: يحذف الدوال والجدولين (ملصقات السيارات تتوقف عن فتح السجل).
drop function if exists public.car_revoke(text);
drop function if exists public.car_token_for_vehicle(text);
drop function if exists public.car_owner_lookup(text);
drop function if exists public.car_public_get(text);
drop function if exists public.car_publish(text, integer, text, jsonb);
drop function if exists public._car_active_token(uuid, text);
drop table if exists public.public_car_tokens;
drop table if exists public.public_cars;
