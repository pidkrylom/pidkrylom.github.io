-- =============================================================
-- Під Крилом — оновлення 8: тарифи
-- Безкоштовно: 1 дитина, блокування додатків, ліміти, блокування телефону.
-- Преміум (99 грн/міс): кілька дітей, дозвіл на нові додатки, «ще часу».
-- Нові батьки: 7 днів Преміуму безкоштовно. Преміум видається промокодами.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

alter table public.profiles add column if not exists premium_until timestamptz;
alter table public.profiles add column if not exists trial_used    boolean not null default false;

-- Тим, хто вже зареєструвався, теж даємо пробні 7 днів
update public.profiles set premium_until = now() + interval '7 days', trial_used = true
where premium_until is null and not trial_used;

-- Промокоди (створює лише власник сервісу через SQL Editor)
create table if not exists public.promo_codes (
  code        text primary key,
  days        int  not null check (days > 0),
  max_uses    int  not null default 1,
  used        int  not null default 0,
  expires_at  timestamptz,
  note        text,
  created_at  timestamptz not null default now()
);
create table if not exists public.promo_redemptions (
  code        text not null references public.promo_codes on delete cascade,
  parent_id   uuid not null references auth.users on delete cascade,
  redeemed_at timestamptz not null default now(),
  primary key (code, parent_id)
);
alter table public.promo_codes       enable row level security;  -- без політик: закрито
alter table public.promo_redemptions enable row level security;
revoke all on table public.promo_codes, public.promo_redemptions from anon, authenticated;

-- Пробний період для нових батьків
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, name, role, premium_until, trial_used)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'name', ''),
    case when new.raw_user_meta_data ->> 'role' = 'mom' then 'mom' else 'dad' end,
    now() + interval '7 days',
    true
  )
  on conflict (id) do nothing;
  return new;
end $$;

create or replace function public._is_premium(p_parent uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select premium_until > now() from public.profiles where id = p_parent), false)
$$;
revoke all on function public._is_premium(uuid) from public, anon, authenticated;

-- Тариф батьків для кабінету
create or replace function public.parent_plan()
returns json language sql stable security definer set search_path = public as $$
  select json_build_object(
    'premium', coalesce(p.premium_until > now(), false),
    'premium_until', p.premium_until,
    'children', (select count(*) from public.children c where c.parent_id = auth.uid()),
    'free_children', 1
  )
  from public.profiles p where p.id = auth.uid()
$$;

-- Ввести промокод
create or replace function public.parent_redeem_promo(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_promo public.promo_codes;
  v_code  text := upper(trim(coalesce(p_code, '')));
  v_until timestamptz;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select * into v_promo from public.promo_codes where code = v_code for update;
  if not found or (v_promo.expires_at is not null and v_promo.expires_at < now()) then
    return json_build_object('error', 'bad_code');
  end if;
  if v_promo.used >= v_promo.max_uses then return json_build_object('error', 'used_up'); end if;
  if exists (select 1 from public.promo_redemptions where code = v_code and parent_id = auth.uid()) then
    return json_build_object('error', 'already');
  end if;
  insert into public.promo_redemptions (code, parent_id) values (v_code, auth.uid());
  update public.promo_codes set used = used + 1 where code = v_code;
  update public.profiles
  set premium_until = greatest(coalesce(premium_until, now()), now()) + make_interval(days => v_promo.days)
  where id = auth.uid()
  returning premium_until into v_until;
  return json_build_object('ok', true, 'premium_until', v_until, 'days', v_promo.days);
end $$;

-- Безкоштовно — лише одна дитина
create or replace function public.parent_claim(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_child public.children;
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;
  if not public._is_premium(auth.uid())
     and (select count(*) from public.children where parent_id = auth.uid()) >= 1 then
    return json_build_object('error', 'need_premium');
  end if;
  if (select count(*) from public.children where parent_id = auth.uid()) >= 5 then
    return json_build_object('error', 'max_children');
  end if;
  update public.children
  set parent_id = auth.uid(), pair_code = null
  where pair_code = regexp_replace(p_code, '\D', '', 'g')
    and parent_id is null
    and created_at > now() - interval '2 days'
  returning * into v_child;
  if not found then
    return json_build_object('error', 'wrong_code');
  end if;
  return json_build_object('child_id', v_child.id, 'name', v_child.name);
end $$;

-- Преміум-функції на боці сервера
create or replace function public._child_premium(p_child uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public._is_premium((select parent_id from public.children where id = p_child))
$$;
revoke all on function public._child_premium(uuid) from public, anon, authenticated;

create or replace function public.child_request_time(p_token text, p_package text, p_label text, p_minutes int, p_message text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid := public._child_by_token(p_token);
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  if not public._child_premium(v_id) then return json_build_object('error', 'need_premium'); end if;
  if coalesce(p_minutes, 0) not between 5 and 240 then return json_build_object('error', 'bad_minutes'); end if;
  update public.requests
  set minutes = p_minutes, message = left(nullif(trim(p_message), ''), 300), label = left(p_label, 100), asked = true, created_at = now()
  where child_id = v_id and kind = 'time' and status = 'pending' and package is not distinct from nullif(p_package, '');
  if not found then
    insert into public.requests (child_id, kind, package, label, minutes, message, code, asked)
    values (v_id, 'time', nullif(p_package, ''), left(p_label, 100), p_minutes,
            left(nullif(trim(p_message), ''), 300), public._new_code(), true);
  end if;
  return json_build_object('ok', true);
end $$;

create or replace function public.child_request_store(p_token text, p_name text, p_message text, p_package text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid := public._child_by_token(p_token);
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  if not public._child_premium(v_id) then return json_build_object('error', 'need_premium'); end if;
  if coalesce(trim(p_name), '') = '' then return json_build_object('error', 'no_name'); end if;
  update public.requests
  set message = left(nullif(trim(p_message), ''), 300), asked = true, created_at = now()
  where child_id = v_id and kind = 'store' and status = 'pending'
    and package is not distinct from nullif(p_package, '');
  if not found then
    insert into public.requests (child_id, kind, package, label, message, code, asked)
    values (v_id, 'store', nullif(left(p_package, 200), ''), left(trim(p_name), 100),
            left(nullif(trim(p_message), ''), 300), public._new_code(), true);
  end if;
  return json_build_object('ok', true);
end $$;

-- Обгортка над child_pin_grant: «ще часу» й новий додаток — Преміум
do $$ begin
  if exists (select 1 from pg_proc where proname = 'child_pin_grant' and pronamespace = 'public'::regnamespace)
     and not exists (select 1 from pg_proc where proname = '_child_pin_grant_core' and pronamespace = 'public'::regnamespace) then
    alter function public.child_pin_grant(text, text, text, text, int, text) rename to _child_pin_grant_core;
  end if;
end $$;
revoke all on function public._child_pin_grant_core(text, text, text, text, int, text) from public, anon, authenticated;

create or replace function public.child_pin_grant(p_token text, p_kind text, p_package text, p_label text, p_minutes int, p_pin text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid := public._child_by_token(p_token);
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  if not public._child_premium(v_id) then return json_build_object('error', 'need_premium'); end if;
  return public._child_pin_grant_core(p_token, p_kind, p_package, p_label, p_minutes, p_pin);
end $$;

-- Звіт: «питати дозволу» діє лише з Преміум
do $$ begin
  if not exists (select 1 from pg_proc where proname = '_child_report_core' and pronamespace = 'public'::regnamespace) then
    alter function public.child_report(text, int, jsonb, boolean) rename to _child_report_core;
  end if;
end $$;
revoke all on function public._child_report_core(text, int, jsonb, boolean) from public, anon, authenticated;

create or replace function public.child_report(p_token text, p_usage_today int, p_apps jsonb, p_protection_ok boolean)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := public._child_by_token(p_token);
  v_approve boolean;
  v_res json;
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  select approve_installs into v_approve from public.children where id = v_id;
  -- Без Преміум нові додатки не чекають дозволу
  if v_approve and not public._child_premium(v_id) then
    update public.children set approve_installs = false where id = v_id;
  end if;
  v_res := public._child_report_core(p_token, p_usage_today, p_apps, p_protection_ok);
  if v_approve and not public._child_premium(v_id) then
    update public.children set approve_installs = true where id = v_id;
  end if;
  return v_res;
end $$;

create or replace function public.child_report(p_token text, p_usage_today int, p_apps jsonb, p_protection_ok boolean,
                                               p_battery int, p_charging boolean)
returns json language plpgsql security definer set search_path = public as $$
declare v_res json;
begin
  v_res := public.child_report(p_token, p_usage_today, p_apps, p_protection_ok);
  update public.children
  set battery = case when p_battery between 0 and 100 then p_battery end, charging = p_charging
  where id = public._child_by_token(p_token);
  return v_res;
end $$;

-- Правила для телефону: + чи є Преміум (без нього approve_installs вимкнено)
do $$ begin
  if not exists (select 1 from pg_proc where proname = '_child_poll_core' and pronamespace = 'public'::regnamespace) then
    alter function public.child_poll(text) rename to _child_poll_core;
  end if;
end $$;
revoke all on function public._child_poll_core(text) from public, anon, authenticated;

create or replace function public.child_poll(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_res     jsonb;
  v_id      uuid := public._child_by_token(p_token);
  v_premium boolean;
begin
  v_res := public._child_poll_core(p_token)::jsonb;
  if v_id is null or v_res ? 'error' then return v_res::json; end if;
  v_premium := public._child_premium(v_id);
  v_res := v_res || jsonb_build_object('premium', v_premium);
  if not v_premium then
    v_res := v_res || jsonb_build_object('approve_installs', false);
  end if;
  return v_res::json;
end $$;

revoke all on function public.parent_plan() from public;
revoke all on function public.parent_redeem_promo(text) from public;
grant execute on function public.parent_plan() to authenticated;
grant execute on function public.parent_redeem_promo(text) to authenticated;
grant execute on function public.parent_claim(text) to authenticated;
grant execute on function public.child_request_time(text, text, text, int, text) to anon, authenticated;
grant execute on function public.child_request_store(text, text, text, text) to anon, authenticated;
grant execute on function public.child_pin_grant(text, text, text, text, int, text) to anon, authenticated;
grant execute on function public.child_report(text, int, jsonb, boolean) to anon, authenticated;
grant execute on function public.child_report(text, int, jsonb, boolean, int, boolean) to anon, authenticated;
grant execute on function public.child_poll(text) to anon, authenticated;

notify pgrst, 'reload schema';

-- -------------------------------------------------------------
-- ЯК СТВОРИТИ ПРОМОКОД (запускати окремо в SQL Editor):
--   insert into public.promo_codes (code, days, max_uses, note)
--   values ('BUBO30', 30, 100, 'Місяць Преміум для перших 100 батьків');
-- code — великими літерами; days — скільки днів Преміум; max_uses — скільки разів можна ввести.
-- -------------------------------------------------------------
