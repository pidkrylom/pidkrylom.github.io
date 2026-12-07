-- =============================================================
-- Під Крилом — схема бази даних Supabase
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- Файл можна запускати повторно: він нічого не ламає.
-- =============================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- Таблиці ----------

-- Профіль батька/матері (створюється автоматично при реєстрації)
create table if not exists public.profiles (
  id          uuid primary key references auth.users on delete cascade,
  name        text not null default '',
  role        text not null default 'dad' check (role in ('dad', 'mom')),
  created_at  timestamptz not null default now()
);

-- Дитина = один телефон дитини
create table if not exists public.children (
  id               uuid primary key default gen_random_uuid(),
  parent_id        uuid references auth.users on delete set null,
  name             text not null,
  device_model     text,
  pair_code        text unique,
  login_email      text unique,
  locked           boolean not null default false,
  daily_limit_min  int check (daily_limit_min is null or daily_limit_min > 0),
  night_enabled    boolean not null default false,
  night_start      time not null default '21:00',
  night_end        time not null default '07:00',
  usage_today_min  int not null default 0,
  protection_ok    boolean not null default false,
  last_seen        timestamptz,
  created_at       timestamptz not null default now()
);

-- Секрети телефону дитини. Ні батьки, ні дитина не читають їх напряму.
create table if not exists public.child_secrets (
  child_id       uuid primary key references public.children on delete cascade,
  device_token   text not null unique,
  password_hash  text
);

-- Додатки на телефоні дитини
create table if not exists public.child_apps (
  child_id        uuid not null references public.children on delete cascade,
  package         text not null,
  label           text not null,
  blocked         boolean not null default false,
  limit_min       int check (limit_min is null or limit_min > 0),
  used_today_min  int not null default 0,
  primary key (child_id, package)
);

-- Заборонені сайти
create table if not exists public.blocked_sites (
  child_id    uuid not null references public.children on delete cascade,
  domain      text not null,
  created_at  timestamptz not null default now(),
  primary key (child_id, domain)
);

-- Події для батьків (вхід на новому телефоні, вимкнений захист)
create table if not exists public.events (
  id          bigserial primary key,
  child_id    uuid not null references public.children on delete cascade,
  kind        text not null,
  message     text not null,
  created_at  timestamptz not null default now()
);

-- ---------- Захист рядків (RLS) ----------

alter table public.profiles      enable row level security;
alter table public.children      enable row level security;
alter table public.child_secrets enable row level security;  -- без політик = доступ закрито
alter table public.child_apps    enable row level security;
alter table public.blocked_sites enable row level security;
alter table public.events        enable row level security;

drop policy if exists "own profile" on public.profiles;
create policy "own profile" on public.profiles
  for all using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists "own children" on public.children;
create policy "own children" on public.children
  for all using (parent_id = auth.uid()) with check (parent_id = auth.uid());

drop policy if exists "own child apps" on public.child_apps;
create policy "own child apps" on public.child_apps
  for all using (exists (select 1 from public.children c where c.id = child_id and c.parent_id = auth.uid()))
  with check (exists (select 1 from public.children c where c.id = child_id and c.parent_id = auth.uid()));

drop policy if exists "own child sites" on public.blocked_sites;
create policy "own child sites" on public.blocked_sites
  for all using (exists (select 1 from public.children c where c.id = child_id and c.parent_id = auth.uid()))
  with check (exists (select 1 from public.children c where c.id = child_id and c.parent_id = auth.uid()));

drop policy if exists "own child events" on public.events;
create policy "own child events" on public.events
  for select using (exists (select 1 from public.children c where c.id = child_id and c.parent_id = auth.uid()));

-- ---------- Профіль при реєстрації ----------

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, name, role)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'name', ''),
    case when new.raw_user_meta_data ->> 'role' = 'mom' then 'mom' else 'dad' end
  )
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------- Функції для телефону дитини ----------

-- 1. Дитина обрала «Я дитина» і ввела ім'я: створюємо запис і код
create or replace function public.child_register(p_name text, p_device text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id    uuid;
  v_code  text;
  v_token text := encode(gen_random_bytes(32), 'hex');
begin
  if coalesce(trim(p_name), '') = '' or length(p_name) > 40 then
    raise exception 'bad name';
  end if;
  loop
    v_code := lpad((floor(random() * 1000000))::int::text, 6, '0');
    exit when not exists (select 1 from public.children where pair_code = v_code);
  end loop;
  insert into public.children (name, device_model, pair_code)
  values (trim(p_name), left(p_device, 80), v_code)
  returning id into v_id;
  insert into public.child_secrets (child_id, device_token) values (v_id, v_token);
  return json_build_object('child_id', v_id, 'token', v_token, 'code', v_code);
end $$;

-- 2. Телефон дитини кожні ~15 с забирає правила
create or replace function public.child_poll(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_child public.children;
  v_parent public.profiles;
begin
  select c.* into v_child
  from public.children c join public.child_secrets s on s.child_id = c.id
  where s.device_token = p_token;
  if not found then
    return json_build_object('error', 'unknown_device');
  end if;

  update public.children set last_seen = now() where id = v_child.id;
  select * into v_parent from public.profiles where id = v_child.parent_id;

  return json_build_object(
    'child_id', v_child.id,
    'name', v_child.name,
    'code', v_child.pair_code,
    'linked', v_child.parent_id is not null,
    'parent_name', v_parent.name,
    'parent_role', v_parent.role,
    'has_login', v_child.login_email is not null,
    'locked', v_child.locked,
    'daily_limit_min', v_child.daily_limit_min,
    'night_enabled', v_child.night_enabled,
    'night_start', to_char(v_child.night_start, 'HH24:MI'),
    'night_end', to_char(v_child.night_end, 'HH24:MI'),
    'apps', coalesce((
      select json_agg(json_build_object('package', a.package, 'blocked', a.blocked, 'limit_min', a.limit_min))
      from public.child_apps a
      where a.child_id = v_child.id and (a.blocked or a.limit_min is not null)
    ), '[]'::json),
    'sites', coalesce((
      select json_agg(b.domain) from public.blocked_sites b where b.child_id = v_child.id
    ), '[]'::json)
  );
end $$;

-- 3. Телефон дитини надсилає список додатків і час використання
-- p_apps = [{"package":"com.zhiliaoapp.musically","label":"TikTok","used":42}, ...]
create or replace function public.child_report(p_token text, p_usage_today int, p_apps jsonb, p_protection_ok boolean)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id uuid;
  v_was_ok boolean;
begin
  select s.child_id, c.protection_ok into v_id, v_was_ok
  from public.child_secrets s join public.children c on c.id = s.child_id
  where s.device_token = p_token;
  if v_id is null then
    return json_build_object('error', 'unknown_device');
  end if;

  if jsonb_typeof(p_apps) = 'array' and jsonb_array_length(p_apps) between 1 and 1000 then
    insert into public.child_apps (child_id, package, label, used_today_min)
    select v_id, left(x ->> 'package', 200), left(coalesce(x ->> 'label', x ->> 'package'), 100),
           greatest(0, coalesce((x ->> 'used')::int, 0))
    from jsonb_array_elements(p_apps) x
    where coalesce(x ->> 'package', '') <> ''
    on conflict (child_id, package)
    do update set label = excluded.label, used_today_min = excluded.used_today_min;

    delete from public.child_apps a
    where a.child_id = v_id
      and not exists (select 1 from jsonb_array_elements(p_apps) x where x ->> 'package' = a.package);
  end if;

  update public.children
  set usage_today_min = greatest(0, coalesce(p_usage_today, 0)),
      protection_ok = coalesce(p_protection_ok, false),
      last_seen = now()
  where id = v_id;

  if v_was_ok and not coalesce(p_protection_ok, false) then
    insert into public.events (child_id, kind, message)
    values (v_id, 'protection_off', 'На телефоні дитини вимкнено захист «Під Крилом»');
  end if;

  return json_build_object('ok', true);
end $$;

-- 4. Дитина входить зі своїм email і паролем (наприклад, на новому телефоні)
create or replace function public.child_login(p_email text, p_password text, p_device text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id    uuid;
  v_token text := encode(gen_random_bytes(32), 'hex');
begin
  select c.id into v_id
  from public.children c join public.child_secrets s on s.child_id = c.id
  where c.login_email = lower(trim(p_email))
    and s.password_hash is not null
    and s.password_hash = crypt(p_password, s.password_hash);
  if v_id is null then
    return json_build_object('error', 'wrong_login');
  end if;

  update public.child_secrets set device_token = v_token where child_id = v_id;
  update public.children set device_model = left(p_device, 80), last_seen = now() where id = v_id;
  insert into public.events (child_id, kind, message)
  values (v_id, 'new_device', 'Дитина увійшла на пристрої: ' || coalesce(left(p_device, 80), 'невідомий'));

  return json_build_object('child_id', v_id, 'token', v_token);
end $$;

-- ---------- Функції для батьків ----------

-- 5. Батько вводить код з телефону дитини
create or replace function public.parent_claim(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_child public.children;
begin
  if auth.uid() is null then
    raise exception 'not signed in';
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

-- 6. Батько створює або змінює email і пароль дитини
create or replace function public.parent_set_child_login(p_child uuid, p_email text, p_password text)
returns json language plpgsql security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from public.children where id = p_child and parent_id = auth.uid()) then
    return json_build_object('error', 'not_your_child');
  end if;
  if length(coalesce(p_password, '')) < 6 then
    return json_build_object('error', 'short_password');
  end if;
  if exists (select 1 from public.children where login_email = lower(trim(p_email)) and id <> p_child) then
    return json_build_object('error', 'email_taken');
  end if;
  update public.children set login_email = lower(trim(p_email)) where id = p_child;
  update public.child_secrets set password_hash = crypt(p_password, gen_salt('bf')) where child_id = p_child;
  return json_build_object('ok', true);
end $$;

-- ---------- Доступи до функцій ----------

revoke all on function public.child_register(text, text)                    from public;
revoke all on function public.child_poll(text)                              from public;
revoke all on function public.child_report(text, int, jsonb, boolean)       from public;
revoke all on function public.child_login(text, text, text)                 from public;
revoke all on function public.parent_claim(text)                            from public;
revoke all on function public.parent_set_child_login(uuid, text, text)      from public;

grant execute on function public.child_register(text, text)               to anon, authenticated;
grant execute on function public.child_poll(text)                         to anon, authenticated;
grant execute on function public.child_report(text, int, jsonb, boolean)  to anon, authenticated;
grant execute on function public.child_login(text, text, text)            to anon, authenticated;
grant execute on function public.parent_claim(text)                       to authenticated;
grant execute on function public.parent_set_child_login(uuid, text, text) to authenticated;


-- =============================================================
-- Під Крилом — оновлення 2
-- Дозвіл на нові додатки, блокування на час, запити дитини,
-- вимкнення контролю за кодом від батьків.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

alter table public.children   add column if not exists approve_installs boolean not null default false;
alter table public.children   add column if not exists locked_until     timestamptz;
alter table public.child_apps add column if not exists pending          boolean not null default false;

-- Запити дитини до батьків: новий додаток або вимкнення контролю
create table if not exists public.requests (
  id          bigserial primary key,
  child_id    uuid not null references public.children on delete cascade,
  kind        text not null check (kind in ('install', 'remove')),
  package     text,
  label       text,
  code        text not null,
  attempts    int  not null default 0,
  asked       boolean not null default false,
  message     text,
  status      text not null default 'pending' check (status in ('pending', 'approved', 'denied')),
  created_at  timestamptz not null default now()
);
create index if not exists requests_child_idx on public.requests (child_id, status);

alter table public.requests enable row level security;
drop policy if exists "own child requests" on public.requests;
create policy "own child requests" on public.requests
  for select using (exists (select 1 from public.children c where c.id = child_id and c.parent_id = auth.uid()));

-- Допоміжне: дитина за токеном телефону
create or replace function public._child_by_token(p_token text)
returns uuid language sql stable security definer set search_path = public as $$
  select child_id from public.child_secrets where device_token = p_token
$$;
revoke all on function public._child_by_token(text) from public, anon, authenticated;

create or replace function public._new_code()
returns text language sql volatile as $$
  select lpad((floor(random() * 1000000))::int::text, 6, '0')
$$;

-- ---------- Телефон дитини: правила ----------
create or replace function public.child_poll(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_child  public.children;
  v_parent public.profiles;
  v_locked boolean;
begin
  select c.* into v_child
  from public.children c join public.child_secrets s on s.child_id = c.id
  where s.device_token = p_token;
  if not found then
    return json_build_object('error', 'unknown_device');
  end if;

  -- Блокування на час закінчилося — знімаємо
  if v_child.locked and v_child.locked_until is not null and v_child.locked_until <= now() then
    update public.children set locked = false, locked_until = null where id = v_child.id;
    v_child.locked := false;
    v_child.locked_until := null;
  end if;
  v_locked := v_child.locked;

  update public.children set last_seen = now() where id = v_child.id;
  select * into v_parent from public.profiles where id = v_child.parent_id;

  return json_build_object(
    'child_id', v_child.id,
    'name', v_child.name,
    'code', v_child.pair_code,
    'linked', v_child.parent_id is not null,
    'parent_name', v_parent.name,
    'parent_role', v_parent.role,
    'has_login', v_child.login_email is not null,
    'locked', v_locked,
    'locked_until_ms', case when v_locked and v_child.locked_until is not null
                            then (extract(epoch from v_child.locked_until) * 1000)::bigint end,
    'daily_limit_min', v_child.daily_limit_min,
    'night_enabled', v_child.night_enabled,
    'night_start', to_char(v_child.night_start, 'HH24:MI'),
    'night_end', to_char(v_child.night_end, 'HH24:MI'),
    'approve_installs', v_child.approve_installs,
    'apps', coalesce((
      select json_agg(json_build_object(
        'package', a.package, 'label', a.label, 'blocked', a.blocked,
        'pending', a.pending, 'limit_min', a.limit_min))
      from public.child_apps a
      where a.child_id = v_child.id and (a.blocked or a.pending or a.limit_min is not null)
    ), '[]'::json),
    'sites', coalesce((
      select json_agg(b.domain) from public.blocked_sites b where b.child_id = v_child.id
    ), '[]'::json),
    'remove_requested', exists (
      select 1 from public.requests r where r.child_id = v_child.id and r.kind = 'remove' and r.status = 'pending'
    )
  );
end $$;

-- ---------- Телефон дитини: звіт (нові додатки чекають дозволу) ----------
create or replace function public.child_report(p_token text, p_usage_today int, p_apps jsonb, p_protection_ok boolean)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id       uuid;
  v_was_ok   boolean;
  v_approve  boolean;
  v_first    boolean;
begin
  select s.child_id, c.protection_ok, c.approve_installs into v_id, v_was_ok, v_approve
  from public.child_secrets s join public.children c on c.id = s.child_id
  where s.device_token = p_token;
  if v_id is null then
    return json_build_object('error', 'unknown_device');
  end if;

  if jsonb_typeof(p_apps) = 'array' and jsonb_array_length(p_apps) between 1 and 1000 then
    v_first := not exists (select 1 from public.child_apps where child_id = v_id);

    -- Нові додатки (яких ще не було) при увімкненому «питати дозволу»
    if v_approve and not v_first then
      insert into public.requests (child_id, kind, package, label, code)
      select v_id, 'install', left(x ->> 'package', 200),
             left(coalesce(x ->> 'label', x ->> 'package'), 100), public._new_code()
      from jsonb_array_elements(p_apps) x
      where coalesce(x ->> 'package', '') <> ''
        and not exists (select 1 from public.child_apps a where a.child_id = v_id and a.package = x ->> 'package')
        and not exists (select 1 from public.requests r where r.child_id = v_id and r.kind = 'install'
                          and r.package = x ->> 'package' and r.status = 'pending');
    end if;

    insert into public.child_apps (child_id, package, label, used_today_min, pending)
    select v_id, left(x ->> 'package', 200), left(coalesce(x ->> 'label', x ->> 'package'), 100),
           greatest(0, coalesce((x ->> 'used')::int, 0)),
           v_approve and not v_first
    from jsonb_array_elements(p_apps) x
    where coalesce(x ->> 'package', '') <> ''
    on conflict (child_id, package)
    do update set label = excluded.label, used_today_min = excluded.used_today_min;

    delete from public.child_apps a
    where a.child_id = v_id
      and not exists (select 1 from jsonb_array_elements(p_apps) x where x ->> 'package' = a.package);
    -- Додаток видалили — його запит більше не потрібен
    delete from public.requests r
    where r.child_id = v_id and r.kind = 'install' and r.status = 'pending'
      and not exists (select 1 from jsonb_array_elements(p_apps) x where x ->> 'package' = r.package);
  end if;

  update public.children
  set usage_today_min = greatest(0, coalesce(p_usage_today, 0)),
      protection_ok = coalesce(p_protection_ok, false),
      last_seen = now()
  where id = v_id;

  if v_was_ok and not coalesce(p_protection_ok, false) then
    insert into public.events (child_id, kind, message)
    values (v_id, 'protection_off', 'На телефоні дитини вимкнено захист «Під Крилом»');
  end if;

  return json_build_object('ok', true);
end $$;

-- ---------- Дитина: «Спитати в повідомленні» ----------
create or replace function public.child_ask(p_token text, p_package text, p_message text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid := public._child_by_token(p_token);
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  update public.requests
  set asked = true, message = left(nullif(trim(p_message), ''), 300)
  where child_id = v_id and kind = 'install' and package = p_package and status = 'pending';
  if not found then return json_build_object('error', 'no_request'); end if;
  return json_build_object('ok', true);
end $$;

-- ---------- Дитина: «Ввести код» для нового додатку ----------
create or replace function public.child_redeem(p_token text, p_package text, p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id  uuid := public._child_by_token(p_token);
  v_req public.requests;
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  select * into v_req from public.requests
  where child_id = v_id and kind = 'install' and package = p_package and status = 'pending'
  order by id desc limit 1;
  if not found then
    -- Можливо, батьки вже дозволили
    if exists (select 1 from public.child_apps where child_id = v_id and package = p_package and not pending and not blocked) then
      return json_build_object('ok', true);
    end if;
    return json_build_object('error', 'no_request');
  end if;
  if v_req.attempts >= 5 then
    return json_build_object('error', 'too_many');
  end if;
  if v_req.code <> regexp_replace(coalesce(p_code, ''), '\D', '', 'g') then
    update public.requests set attempts = attempts + 1 where id = v_req.id;
    return json_build_object('error', 'wrong_code');
  end if;
  update public.requests set status = 'approved' where id = v_req.id;
  update public.child_apps set pending = false, blocked = false where child_id = v_id and package = p_package;
  return json_build_object('ok', true);
end $$;

-- ---------- Дитина: просить вимкнути контроль ----------
create or replace function public.child_request_removal(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid := public._child_by_token(p_token);
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  if not exists (select 1 from public.requests where child_id = v_id and kind = 'remove' and status = 'pending') then
    insert into public.requests (child_id, kind, code, asked) values (v_id, 'remove', public._new_code(), true);
  end if;
  return json_build_object('ok', true);
end $$;

-- ---------- Дитина: вводить код від батьків і вимикає контроль ----------
create or replace function public.child_confirm_removal(p_token text, p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id  uuid := public._child_by_token(p_token);
  v_req public.requests;
begin
  if v_id is null then return json_build_object('ok', true, 'removed', true); end if;
  select * into v_req from public.requests
  where child_id = v_id and kind = 'remove' and status = 'pending' order by id desc limit 1;
  if not found then return json_build_object('error', 'no_request'); end if;
  if v_req.attempts >= 5 then return json_build_object('error', 'too_many'); end if;
  if v_req.code <> regexp_replace(coalesce(p_code, ''), '\D', '', 'g') then
    update public.requests set attempts = attempts + 1 where id = v_req.id;
    return json_build_object('error', 'wrong_code');
  end if;
  delete from public.children where id = v_id;  -- разом з усіма правилами й даними
  return json_build_object('ok', true, 'removed', true);
end $$;

-- ---------- Батьки: дозволити / заборонити запит ----------
create or replace function public.parent_resolve_request(p_id bigint, p_approve boolean)
returns json language plpgsql security definer set search_path = public as $$
declare v_req public.requests;
begin
  select r.* into v_req from public.requests r join public.children c on c.id = r.child_id
  where r.id = p_id and c.parent_id = auth.uid() and r.status = 'pending';
  if not found then return json_build_object('error', 'not_found'); end if;

  if v_req.kind = 'install' then
    update public.requests set status = case when p_approve then 'approved' else 'denied' end where id = p_id;
    update public.child_apps set pending = false, blocked = not p_approve
    where child_id = v_req.child_id and package = v_req.package;
  else
    if p_approve then
      delete from public.children where id = v_req.child_id;
    else
      update public.requests set status = 'denied' where id = p_id;
    end if;
  end if;
  return json_build_object('ok', true);
end $$;

-- ---------- Доступи ----------
revoke all on function public.child_poll(text)                           from public;
revoke all on function public.child_report(text, int, jsonb, boolean)    from public;
revoke all on function public.child_ask(text, text, text)                from public;
revoke all on function public.child_redeem(text, text, text)             from public;
revoke all on function public.child_request_removal(text)                from public;
revoke all on function public.child_confirm_removal(text, text)          from public;
revoke all on function public.parent_resolve_request(bigint, boolean)    from public;

grant execute on function public.child_poll(text)                        to anon, authenticated;
grant execute on function public.child_report(text, int, jsonb, boolean) to anon, authenticated;
grant execute on function public.child_ask(text, text, text)             to anon, authenticated;
grant execute on function public.child_redeem(text, text, text)          to anon, authenticated;
grant execute on function public.child_request_removal(text)             to anon, authenticated;
grant execute on function public.child_confirm_removal(text, text)       to anon, authenticated;
grant execute on function public.parent_resolve_request(bigint, boolean) to authenticated;

-- Оновити кеш API, щоб нові колонки одразу стали доступні
notify pgrst, 'reload schema';


-- =============================================================
-- Під Крилом — оновлення 3: «Код батьків»
-- Батьки самі створюють свій код (4–8 цифр). Дитина вводить його,
-- щоб відкрити новий додаток або вимкнути батьківський контроль.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

create table if not exists public.parent_secrets (
  parent_id  uuid primary key references auth.users on delete cascade,
  pin_hash   text not null,
  updated_at timestamptz not null default now()
);
alter table public.parent_secrets enable row level security;  -- без політик: прочитати не може ніхто

-- Батьки створюють або змінюють код
create or replace function public.parent_set_pin(p_pin text)
returns json language plpgsql security definer set search_path = public, extensions as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if coalesce(p_pin, '') !~ '^[0-9]{4,8}$' then
    return json_build_object('error', 'bad_pin');
  end if;
  insert into public.parent_secrets (parent_id, pin_hash)
  values (auth.uid(), crypt(p_pin, gen_salt('bf')))
  on conflict (parent_id) do update set pin_hash = excluded.pin_hash, updated_at = now();
  return json_build_object('ok', true);
end $$;

create or replace function public.parent_has_pin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.parent_secrets where parent_id = auth.uid())
$$;

-- Перевірка коду батьків для дитини
create or replace function public._check_parent_pin(p_child uuid, p_pin text)
returns text language plpgsql stable security definer set search_path = public, extensions as $$
declare v_hash text;
begin
  select ps.pin_hash into v_hash
  from public.children c join public.parent_secrets ps on ps.parent_id = c.parent_id
  where c.id = p_child;
  if v_hash is null then return 'no_pin'; end if;
  if crypt(regexp_replace(coalesce(p_pin, ''), '\D', '', 'g'), v_hash) = v_hash then return 'ok'; end if;
  return 'wrong_code';
end $$;
revoke all on function public._check_parent_pin(uuid, text) from public, anon, authenticated;

-- Дитина вводить код батьків для нового додатку
create or replace function public.child_redeem(p_token text, p_package text, p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id  uuid := public._child_by_token(p_token);
  v_req public.requests;
  v_res text;
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  select * into v_req from public.requests
  where child_id = v_id and kind = 'install' and package = p_package and status = 'pending'
  order by id desc limit 1;
  if not found then
    if exists (select 1 from public.child_apps where child_id = v_id and package = p_package and not pending and not blocked) then
      return json_build_object('ok', true);
    end if;
    return json_build_object('error', 'no_request');
  end if;
  if v_req.attempts >= 5 then return json_build_object('error', 'too_many'); end if;
  v_res := public._check_parent_pin(v_id, p_code);
  if v_res = 'no_pin' then return json_build_object('error', 'no_pin'); end if;
  if v_res <> 'ok' then
    update public.requests set attempts = attempts + 1 where id = v_req.id;
    return json_build_object('error', 'wrong_code');
  end if;
  update public.requests set status = 'approved' where id = v_req.id;
  update public.child_apps set pending = false, blocked = false where child_id = v_id and package = p_package;
  return json_build_object('ok', true);
end $$;

-- Дитина вводить код батьків, щоб вимкнути контроль
create or replace function public.child_confirm_removal(p_token text, p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id  uuid := public._child_by_token(p_token);
  v_req public.requests;
  v_res text;
begin
  if v_id is null then return json_build_object('ok', true, 'removed', true); end if;
  select * into v_req from public.requests
  where child_id = v_id and kind = 'remove' and status = 'pending' order by id desc limit 1;
  if not found then return json_build_object('error', 'no_request'); end if;
  if v_req.attempts >= 5 then return json_build_object('error', 'too_many'); end if;
  v_res := public._check_parent_pin(v_id, p_code);
  if v_res = 'no_pin' then return json_build_object('error', 'no_pin'); end if;
  if v_res <> 'ok' then
    update public.requests set attempts = attempts + 1 where id = v_req.id;
    return json_build_object('error', 'wrong_code');
  end if;
  delete from public.children where id = v_id;
  return json_build_object('ok', true, 'removed', true);
end $$;

revoke all on function public.parent_set_pin(text) from public;
revoke all on function public.parent_has_pin() from public;
grant execute on function public.parent_set_pin(text) to authenticated;
grant execute on function public.parent_has_pin() to authenticated;
grant execute on function public.child_redeem(text, text, text) to anon, authenticated;
grant execute on function public.child_confirm_removal(text, text) to anon, authenticated;

notify pgrst, 'reload schema';


-- =============================================================
-- Під Крилом — оновлення 4
-- «Попросити ще часу» (для телефону або додатку), запит на новий
-- додаток ДО встановлення, відповіді батьків дитині.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

alter table public.children   add column if not exists free_until    timestamptz;  -- додатковий час для всього телефону
alter table public.children   add column if not exists install_until timestamptz;  -- до цього часу можна встановлювати
alter table public.child_apps add column if not exists free_until    timestamptz;  -- додатковий час для додатку
alter table public.requests   add column if not exists minutes       int;
alter table public.requests   add column if not exists child_seen    boolean not null default false;
alter table public.requests   add column if not exists resolved_at   timestamptz;

alter table public.requests drop constraint if exists requests_kind_check;
alter table public.requests add constraint requests_kind_check check (kind in ('install', 'remove', 'time', 'store'));

-- ---------- Застосувати схвалений запит ----------
create or replace function public._apply_request(p_req public.requests, p_approve boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.requests
  set status = case when p_approve then 'approved' else 'denied' end, resolved_at = now()
  where id = p_req.id;

  if p_req.kind = 'install' then
    update public.child_apps set pending = false, blocked = not p_approve
    where child_id = p_req.child_id and package = p_req.package;
  elsif p_req.kind = 'time' and p_approve then
    if p_req.package is null then
      update public.children
      set free_until = greatest(coalesce(free_until, now()), now()) + make_interval(mins => coalesce(p_req.minutes, 15))
      where id = p_req.child_id;
    else
      update public.child_apps
      set free_until = greatest(coalesce(free_until, now()), now()) + make_interval(mins => coalesce(p_req.minutes, 15))
      where child_id = p_req.child_id and package = p_req.package;
    end if;
  elsif p_req.kind = 'store' and p_approve then
    update public.children set install_until = now() + interval '30 minutes' where id = p_req.child_id;
  end if;
end $$;
revoke all on function public._apply_request(public.requests, boolean) from public, anon, authenticated;

-- ---------- Батьки: дозволити / відхилити ----------
create or replace function public.parent_resolve_request(p_id bigint, p_approve boolean)
returns json language plpgsql security definer set search_path = public as $$
declare v_req public.requests;
begin
  select r.* into v_req from public.requests r join public.children c on c.id = r.child_id
  where r.id = p_id and c.parent_id = auth.uid() and r.status = 'pending';
  if not found then return json_build_object('error', 'not_found'); end if;

  if v_req.kind = 'remove' then
    if p_approve then
      delete from public.children where id = v_req.child_id;
    else
      update public.requests set status = 'denied', resolved_at = now() where id = p_id;
    end if;
  else
    perform public._apply_request(v_req, p_approve);
  end if;
  return json_build_object('ok', true);
end $$;

-- ---------- Дитина: попросити ще часу ----------
-- p_package = null — для всього телефону
create or replace function public.child_request_time(p_token text, p_package text, p_label text, p_minutes int, p_message text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid := public._child_by_token(p_token);
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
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

-- ---------- Дитина: попросити дозволу встановити новий додаток ----------
create or replace function public.child_request_store(p_token text, p_name text, p_message text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid := public._child_by_token(p_token);
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  if coalesce(trim(p_name), '') = '' then return json_build_object('error', 'no_name'); end if;
  insert into public.requests (child_id, kind, label, message, code, asked)
  values (v_id, 'store', left(trim(p_name), 100), left(nullif(trim(p_message), ''), 300), public._new_code(), true);
  return json_build_object('ok', true);
end $$;

-- ---------- Дитина: код батьків замість очікування ----------
-- p_kind: 'time' (з p_package або null і p_minutes) або 'store' (p_label — назва додатку)
create or replace function public.child_pin_grant(p_token text, p_kind text, p_package text, p_label text, p_minutes int, p_pin text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id  uuid := public._child_by_token(p_token);
  v_req public.requests;
  v_res text;
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  if p_kind not in ('time', 'store') then return json_build_object('error', 'bad_kind'); end if;

  -- Шукаємо або створюємо запит (на ньому рахуються спроби)
  select * into v_req from public.requests
  where child_id = v_id and kind = p_kind and status = 'pending'
    and (p_kind = 'store' or package is not distinct from nullif(p_package, ''))
  order by id desc limit 1;
  if not found then
    insert into public.requests (child_id, kind, package, label, minutes, code)
    values (v_id, p_kind, nullif(p_package, ''), left(coalesce(p_label, ''), 100), coalesce(p_minutes, 15), public._new_code())
    returning * into v_req;
  end if;
  if v_req.attempts >= 5 then return json_build_object('error', 'too_many'); end if;

  v_res := public._check_parent_pin(v_id, p_pin);
  if v_res = 'no_pin' then return json_build_object('error', 'no_pin'); end if;
  if v_res <> 'ok' then
    update public.requests set attempts = attempts + 1 where id = v_req.id;
    return json_build_object('error', 'wrong_code');
  end if;

  if p_minutes is not null then v_req.minutes := p_minutes; end if;
  update public.requests set minutes = v_req.minutes, child_seen = true where id = v_req.id;
  perform public._apply_request(v_req, true);
  return json_build_object('ok', true);
end $$;

-- ---------- Звіт телефону: у «вікні встановлення» нові додатки не чекають ----------
create or replace function public.child_report(p_token text, p_usage_today int, p_apps jsonb, p_protection_ok boolean)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id       uuid;
  v_was_ok   boolean;
  v_approve  boolean;
  v_first    boolean;
begin
  select s.child_id, c.protection_ok,
         c.approve_installs and not coalesce(c.install_until > now(), false)
    into v_id, v_was_ok, v_approve
  from public.child_secrets s join public.children c on c.id = s.child_id
  where s.device_token = p_token;
  if v_id is null then
    return json_build_object('error', 'unknown_device');
  end if;

  if jsonb_typeof(p_apps) = 'array' and jsonb_array_length(p_apps) between 1 and 1000 then
    v_first := not exists (select 1 from public.child_apps where child_id = v_id);

    if v_approve and not v_first then
      insert into public.requests (child_id, kind, package, label, code)
      select v_id, 'install', left(x ->> 'package', 200),
             left(coalesce(x ->> 'label', x ->> 'package'), 100), public._new_code()
      from jsonb_array_elements(p_apps) x
      where coalesce(x ->> 'package', '') <> ''
        and not exists (select 1 from public.child_apps a where a.child_id = v_id and a.package = x ->> 'package')
        and not exists (select 1 from public.requests r where r.child_id = v_id and r.kind = 'install'
                          and r.package = x ->> 'package' and r.status = 'pending');
    end if;

    insert into public.child_apps (child_id, package, label, used_today_min, pending)
    select v_id, left(x ->> 'package', 200), left(coalesce(x ->> 'label', x ->> 'package'), 100),
           greatest(0, coalesce((x ->> 'used')::int, 0)),
           v_approve and not v_first
    from jsonb_array_elements(p_apps) x
    where coalesce(x ->> 'package', '') <> ''
    on conflict (child_id, package)
    do update set label = excluded.label, used_today_min = excluded.used_today_min;

    delete from public.child_apps a
    where a.child_id = v_id
      and not exists (select 1 from jsonb_array_elements(p_apps) x where x ->> 'package' = a.package);
    delete from public.requests r
    where r.child_id = v_id and r.kind = 'install' and r.status = 'pending'
      and not exists (select 1 from jsonb_array_elements(p_apps) x where x ->> 'package' = r.package);
  end if;

  update public.children
  set usage_today_min = greatest(0, coalesce(p_usage_today, 0)),
      protection_ok = coalesce(p_protection_ok, false),
      last_seen = now()
  where id = v_id;

  if v_was_ok and not coalesce(p_protection_ok, false) then
    insert into public.events (child_id, kind, message)
    values (v_id, 'protection_off', 'На телефоні дитини вимкнено захист «Під Крилом»');
  end if;

  return json_build_object('ok', true);
end $$;

-- ---------- Правила для телефону: + вільний час, вікно встановлення, відповіді ----------
create or replace function public.child_poll(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_child   public.children;
  v_parent  public.profiles;
  v_locked  boolean;
  v_answers json;
begin
  select c.* into v_child
  from public.children c join public.child_secrets s on s.child_id = c.id
  where s.device_token = p_token;
  if not found then
    return json_build_object('error', 'unknown_device');
  end if;

  if v_child.locked and v_child.locked_until is not null and v_child.locked_until <= now() then
    update public.children set locked = false, locked_until = null where id = v_child.id;
    v_child.locked := false;
    v_child.locked_until := null;
  end if;
  v_locked := v_child.locked;

  update public.children set last_seen = now() where id = v_child.id;
  select * into v_parent from public.profiles where id = v_child.parent_id;

  -- Відповіді батьків, які дитина ще не бачила
  select coalesce(json_agg(json_build_object('kind', r.kind, 'label', r.label, 'package', r.package,
                                             'minutes', r.minutes, 'approved', r.status = 'approved')), '[]'::json)
    into v_answers
  from public.requests r
  where r.child_id = v_child.id and r.status <> 'pending' and not r.child_seen and r.kind <> 'remove';
  update public.requests set child_seen = true
  where child_id = v_child.id and status <> 'pending' and not child_seen;

  return json_build_object(
    'child_id', v_child.id,
    'name', v_child.name,
    'code', v_child.pair_code,
    'linked', v_child.parent_id is not null,
    'parent_name', v_parent.name,
    'parent_role', v_parent.role,
    'has_login', v_child.login_email is not null,
    'locked', v_locked,
    'locked_until_ms', case when v_locked and v_child.locked_until is not null
                            then (extract(epoch from v_child.locked_until) * 1000)::bigint end,
    'free_until_ms', case when v_child.free_until > now() then (extract(epoch from v_child.free_until) * 1000)::bigint end,
    'install_until_ms', case when v_child.install_until > now() then (extract(epoch from v_child.install_until) * 1000)::bigint end,
    'daily_limit_min', v_child.daily_limit_min,
    'night_enabled', v_child.night_enabled,
    'night_start', to_char(v_child.night_start, 'HH24:MI'),
    'night_end', to_char(v_child.night_end, 'HH24:MI'),
    'approve_installs', v_child.approve_installs,
    'apps', coalesce((
      select json_agg(json_build_object(
        'package', a.package, 'label', a.label, 'blocked', a.blocked,
        'pending', a.pending, 'limit_min', a.limit_min,
        'free_until_ms', case when a.free_until > now() then (extract(epoch from a.free_until) * 1000)::bigint end))
      from public.child_apps a
      where a.child_id = v_child.id and (a.blocked or a.pending or a.limit_min is not null)
    ), '[]'::json),
    'sites', coalesce((
      select json_agg(b.domain) from public.blocked_sites b where b.child_id = v_child.id
    ), '[]'::json),
    'remove_requested', exists (
      select 1 from public.requests r where r.child_id = v_child.id and r.kind = 'remove' and r.status = 'pending'
    ),
    'pending_time', exists (
      select 1 from public.requests r where r.child_id = v_child.id and r.kind = 'time' and r.status = 'pending' and r.asked
    ),
    'answers', v_answers
  );
end $$;

revoke all on function public.child_request_time(text, text, text, int, text)          from public;
revoke all on function public.child_request_store(text, text, text)                     from public;
revoke all on function public.child_pin_grant(text, text, text, text, int, text)       from public;
grant execute on function public.child_request_time(text, text, text, int, text)       to anon, authenticated;
grant execute on function public.child_request_store(text, text, text)                  to anon, authenticated;
grant execute on function public.child_pin_grant(text, text, text, text, int, text)    to anon, authenticated;
grant execute on function public.child_poll(text)                                       to anon, authenticated;
grant execute on function public.child_report(text, int, jsonb, boolean)                to anon, authenticated;
grant execute on function public.parent_resolve_request(bigint, boolean)                to authenticated;

notify pgrst, 'reload schema';


-- =============================================================
-- Під Крилом — оновлення 5
-- Шкільний час, «Завжди дозволені» додатки, ліміт по днях тижня,
-- заряд батареї телефону дитини.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

alter table public.children add column if not exists school_enabled     boolean not null default false;
alter table public.children add column if not exists school_start       time    not null default '08:30';
alter table public.children add column if not exists school_end         time    not null default '14:00';
alter table public.children add column if not exists school_days        int[]   not null default '{1,2,3,4,5}';
alter table public.children add column if not exists school_breaks      jsonb   not null default '[]';
alter table public.children add column if not exists weekly_limits      jsonb;          -- {"1":120,...,"7":240}; null — однаковий ліміт
alter table public.children add column if not exists unlimited_at_night boolean not null default false;
alter table public.children add column if not exists battery            int;
alter table public.children add column if not exists charging           boolean;
alter table public.child_apps add column if not exists unlimited        boolean not null default false;

-- Звіт телефону з батареєю (стара версія без батареї теж працює)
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

-- Правила для телефону: + шкільний час, ліміти по днях, «завжди дозволені»
create or replace function public.child_poll(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_child   public.children;
  v_parent  public.profiles;
  v_locked  boolean;
  v_answers json;
begin
  select c.* into v_child
  from public.children c join public.child_secrets s on s.child_id = c.id
  where s.device_token = p_token;
  if not found then
    return json_build_object('error', 'unknown_device');
  end if;

  if v_child.locked and v_child.locked_until is not null and v_child.locked_until <= now() then
    update public.children set locked = false, locked_until = null where id = v_child.id;
    v_child.locked := false;
    v_child.locked_until := null;
  end if;
  v_locked := v_child.locked;

  update public.children set last_seen = now() where id = v_child.id;
  select * into v_parent from public.profiles where id = v_child.parent_id;

  select coalesce(json_agg(json_build_object('kind', r.kind, 'label', r.label, 'package', r.package,
                                             'minutes', r.minutes, 'approved', r.status = 'approved')), '[]'::json)
    into v_answers
  from public.requests r
  where r.child_id = v_child.id and r.status <> 'pending' and not r.child_seen and r.kind <> 'remove';
  update public.requests set child_seen = true
  where child_id = v_child.id and status <> 'pending' and not child_seen;

  return json_build_object(
    'child_id', v_child.id,
    'name', v_child.name,
    'code', v_child.pair_code,
    'linked', v_child.parent_id is not null,
    'parent_name', v_parent.name,
    'parent_role', v_parent.role,
    'has_login', v_child.login_email is not null,
    'locked', v_locked,
    'locked_until_ms', case when v_locked and v_child.locked_until is not null
                            then (extract(epoch from v_child.locked_until) * 1000)::bigint end,
    'free_until_ms', case when v_child.free_until > now() then (extract(epoch from v_child.free_until) * 1000)::bigint end,
    'install_until_ms', case when v_child.install_until > now() then (extract(epoch from v_child.install_until) * 1000)::bigint end,
    'daily_limit_min', v_child.daily_limit_min,
    'weekly_limits', v_child.weekly_limits,
    'night_enabled', v_child.night_enabled,
    'night_start', to_char(v_child.night_start, 'HH24:MI'),
    'night_end', to_char(v_child.night_end, 'HH24:MI'),
    'unlimited_at_night', v_child.unlimited_at_night,
    'school_enabled', v_child.school_enabled,
    'school_start', to_char(v_child.school_start, 'HH24:MI'),
    'school_end', to_char(v_child.school_end, 'HH24:MI'),
    'school_days', to_json(v_child.school_days),
    'school_breaks', v_child.school_breaks,
    'approve_installs', v_child.approve_installs,
    'apps', coalesce((
      select json_agg(json_build_object(
        'package', a.package, 'label', a.label, 'blocked', a.blocked,
        'pending', a.pending, 'limit_min', a.limit_min, 'unlimited', a.unlimited,
        'free_until_ms', case when a.free_until > now() then (extract(epoch from a.free_until) * 1000)::bigint end))
      from public.child_apps a
      where a.child_id = v_child.id and (a.blocked or a.pending or a.limit_min is not null or a.unlimited)
    ), '[]'::json),
    'sites', coalesce((
      select json_agg(b.domain) from public.blocked_sites b where b.child_id = v_child.id
    ), '[]'::json),
    'remove_requested', exists (
      select 1 from public.requests r where r.child_id = v_child.id and r.kind = 'remove' and r.status = 'pending'
    ),
    'pending_time', exists (
      select 1 from public.requests r where r.child_id = v_child.id and r.kind = 'time' and r.status = 'pending' and r.asked
    ),
    'answers', v_answers
  );
end $$;

revoke all on function public.child_report(text, int, jsonb, boolean, int, boolean) from public;
grant execute on function public.child_report(text, int, jsonb, boolean, int, boolean) to anon, authenticated;
grant execute on function public.child_poll(text) to anon, authenticated;

notify pgrst, 'reload schema';


-- =============================================================
-- Під Крилом — доступ до таблиць для нових проєктів Supabase
-- (у нових проєктах таблиці закриті за замовчуванням).
-- Хто що бачить, як і раніше вирішують правила рядків (RLS).
-- =============================================================

grant usage on schema public to anon, authenticated;

grant select, insert, update, delete on table
  public.profiles, public.children, public.child_apps,
  public.blocked_sites, public.events, public.requests
to authenticated;

grant usage, select on all sequences in schema public to authenticated;

-- Секрети не відкриваємо нікому
revoke all on table public.child_secrets  from anon, authenticated;
revoke all on table public.parent_secrets from anon, authenticated;

notify pgrst, 'reload schema';


-- =============================================================
-- Під Крилом — оновлення 7
-- Запит на встановлення з назвою пакета (щоб після дозволу
-- завантаження почалося само) і «Це не мій тато/мама» після коду.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

-- Запит на новий додаток разом із пакетом з Play Маркету
create or replace function public.child_request_store(p_token text, p_name text, p_message text, p_package text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid := public._child_by_token(p_token);
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  if coalesce(trim(p_name), '') = '' then return json_build_object('error', 'no_name'); end if;
  -- Один запит на той самий додаток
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

-- Дитина каже «Ні, це не мій тато/мама»: від'єднуємо і даємо новий код
create or replace function public.child_reject_parent(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_id   uuid := public._child_by_token(p_token);
  v_code text;
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  loop
    v_code := public._new_code();
    exit when not exists (select 1 from public.children where pair_code = v_code);
  end loop;
  update public.children
  set parent_id = null, pair_code = v_code, created_at = now(),
      locked = false, locked_until = null
  where id = v_id;
  delete from public.requests where child_id = v_id;
  return json_build_object('ok', true, 'code', v_code);
end $$;

revoke all on function public.child_request_store(text, text, text, text) from public;
revoke all on function public.child_reject_parent(text) from public;
grant execute on function public.child_request_store(text, text, text, text) to anon, authenticated;
grant execute on function public.child_reject_parent(text) to anon, authenticated;

notify pgrst, 'reload schema';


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


-- =============================================================
-- Під Крилом — оновлення 9
-- Адмін-панель для працівників (ролі, обов'язкова 2FA, журнал дій),
-- чат батьків з підтримкою, продажі промокодів з підтвердженням,
-- доступ підтримки за дозволом батьків, тариф Преміум+ і завдання.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

-- ---------- Ціни ----------
-- Преміум: 99 грн/міс, 799 грн/рік. Преміум+: 149 грн/міс, 1199 грн/рік.
create or replace function public._price(p_tier text, p_months int)
returns int language sql immutable as $$
  select case
    when p_tier = 'plus' and p_months >= 12 then 1199
    when p_tier = 'plus' then 149 * greatest(p_months, 1)
    when p_months >= 12 then 799
    else 99 * greatest(p_months, 1)
  end
$$;

-- ---------- Тарифи: Преміум і Преміум+ ----------
alter table public.profiles    add column if not exists tier          text not null default 'premium' check (tier in ('premium', 'plus'));
alter table public.profiles    add column if not exists support_until timestamptz;  -- доступ підтримки, який дали батьки
alter table public.promo_codes add column if not exists tier          text not null default 'premium' check (tier in ('premium', 'plus'));

create or replace function public._tier(p_parent uuid)
returns text language sql stable security definer set search_path = public as $$
  select case when p.premium_until > now() then p.tier else 'free' end
  from public.profiles p where p.id = p_parent
$$;
revoke all on function public._tier(uuid) from public, anon, authenticated;

create or replace function public._max_children(p_tier text)
returns int language sql immutable as $$
  select case p_tier when 'plus' then 10 when 'premium' then 5 else 1 end
$$;

create or replace function public.parent_plan()
returns json language sql stable security definer set search_path = public as $$
  select json_build_object(
    'premium', coalesce(p.premium_until > now(), false),
    'tier', coalesce(public._tier(p.id), 'free'),
    'premium_until', p.premium_until,
    'support_until', case when p.support_until > now() then p.support_until end,
    'children', (select count(*) from public.children c where c.parent_id = auth.uid()),
    'max_children', public._max_children(coalesce(public._tier(p.id), 'free'))
  )
  from public.profiles p where p.id = auth.uid()
$$;

create or replace function public.parent_claim(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_child public.children;
  v_tier  text;
  v_count int;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  v_tier := coalesce(public._tier(auth.uid()), 'free');
  select count(*) into v_count from public.children where parent_id = auth.uid();
  if v_count >= public._max_children(v_tier) then
    return json_build_object('error', case v_tier when 'free' then 'need_premium' when 'premium' then 'need_plus' else 'max_children' end);
  end if;
  update public.children
  set parent_id = auth.uid(), pair_code = null
  where pair_code = regexp_replace(p_code, '\D', '', 'g')
    and parent_id is null
    and created_at > now() - interval '2 days'
  returning * into v_child;
  if not found then return json_build_object('error', 'wrong_code'); end if;
  return json_build_object('child_id', v_child.id, 'name', v_child.name);
end $$;

-- ---------- Працівники, 2FA і журнал дій ----------
create table if not exists public.staff (
  user_id    uuid primary key references auth.users on delete cascade,
  email      text not null,
  name       text not null default '',
  role       text not null check (role in ('owner', 'sales', 'support')),
  active     boolean not null default true,
  added_by   uuid references auth.users,
  created_at timestamptz not null default now()
);
create table if not exists public.staff_audit (
  id         bigserial primary key,
  staff_id   uuid references auth.users on delete set null,
  staff_email text,
  action     text not null,
  details    jsonb not null default '{}',
  created_at timestamptz not null default now()
);
alter table public.staff       enable row level security;  -- без політик: лише через функції
alter table public.staff_audit enable row level security;
revoke all on table public.staff, public.staff_audit from anon, authenticated;

-- Чи пройдено двоетапну перевірку (код з Google Authenticator) у цьому вході
create or replace function public._aal2()
returns boolean language sql stable as $$
  select coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
$$;

-- Роль працівника — лише якщо він активний і ввійшов з 2FA
create or replace function public._staff_role()
returns text language sql stable security definer set search_path = public as $$
  select s.role from public.staff s
  where s.user_id = auth.uid() and s.active and public._aal2()
$$;
revoke all on function public._staff_role() from public, anon, authenticated;

create or replace function public._require_staff(p_roles text[])
returns text language plpgsql stable security definer set search_path = public as $$
declare v_role text := public._staff_role();
begin
  if v_role is null or not (v_role = any(p_roles) or v_role = 'owner') then
    raise exception 'access denied' using errcode = '42501';
  end if;
  return v_role;
end $$;
revoke all on function public._require_staff(text[]) from public, anon, authenticated;

create or replace function public._audit(p_action text, p_details jsonb)
returns void language sql security definer set search_path = public as $$
  insert into public.staff_audit (staff_id, staff_email, action, details)
  values (auth.uid(), (select email from public.staff where user_id = auth.uid()), p_action, coalesce(p_details, '{}'))
$$;
revoke all on function public._audit(text, jsonb) from public, anon, authenticated;

-- Хто я в адмін-панелі (працює і до 2FA, щоб сторінка знала, що попросити код)
create or replace function public.staff_me()
returns json language sql stable security definer set search_path = public as $$
  select json_build_object('role', s.role, 'name', s.name, 'email', s.email, 'aal2', public._aal2())
  from public.staff s where s.user_id = auth.uid() and s.active
$$;

-- ---------- Чат батьків з підтримкою ----------
create table if not exists public.support_threads (
  parent_id      uuid primary key references auth.users on delete cascade,
  status         text not null default 'open' check (status in ('open', 'closed')),
  flagged        boolean not null default false,
  staff_unread   int not null default 0,
  parent_unread  int not null default 0,
  updated_at     timestamptz not null default now()
);
create table if not exists public.support_messages (
  id          bigserial primary key,
  parent_id   uuid not null references auth.users on delete cascade,
  from_staff  boolean not null default false,
  staff_name  text,
  system      boolean not null default false,
  body        text not null check (length(body) between 1 and 2000),
  created_at  timestamptz not null default now()
);
create index if not exists support_messages_parent_idx on public.support_messages (parent_id, id);
alter table public.support_threads  enable row level security;
alter table public.support_messages enable row level security;
revoke all on table public.support_threads, public.support_messages from anon, authenticated;

create or replace function public._post_message(p_parent uuid, p_from_staff boolean, p_staff_name text, p_system boolean, p_body text, p_flag boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.support_messages (parent_id, from_staff, staff_name, system, body)
  values (p_parent, p_from_staff, p_staff_name, p_system, left(trim(p_body), 2000));
  insert into public.support_threads (parent_id, status, flagged, staff_unread, parent_unread, updated_at)
  values (p_parent, 'open', p_flag, case when p_from_staff then 0 else 1 end, case when p_from_staff then 1 else 0 end, now())
  on conflict (parent_id) do update set
    status = 'open',
    flagged = support_threads.flagged or p_flag,
    staff_unread = case when p_from_staff then 0 else support_threads.staff_unread + 1 end,
    parent_unread = case when p_from_staff then support_threads.parent_unread + 1 else 0 end,
    updated_at = now();
end $$;
revoke all on function public._post_message(uuid, boolean, text, boolean, text, boolean) from public, anon, authenticated;

create or replace function public.parent_send_message(p_body text)
returns json language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if coalesce(trim(p_body), '') = '' then return json_build_object('error', 'empty'); end if;
  -- Не більше 20 повідомлень за 10 хвилин
  if (select count(*) from public.support_messages where parent_id = auth.uid() and not from_staff
      and created_at > now() - interval '10 minutes') >= 20 then
    return json_build_object('error', 'too_fast');
  end if;
  perform public._post_message(auth.uid(), false, null, false, p_body, false);
  return json_build_object('ok', true);
end $$;

create or replace function public.parent_messages()
returns json language plpgsql security definer set search_path = public as $$
declare v json;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select coalesce(json_agg(json_build_object('id', m.id, 'from_staff', m.from_staff, 'staff_name', m.staff_name,
                                             'system', m.system, 'body', m.body, 'created_at', m.created_at) order by m.id), '[]')
    into v
  from (select * from public.support_messages where parent_id = auth.uid() order by id desc limit 200) m;
  update public.support_threads set parent_unread = 0 where parent_id = auth.uid();
  return v;
end $$;

create or replace function public.parent_unread()
returns int language sql stable security definer set search_path = public as $$
  select coalesce((select parent_unread from public.support_threads where parent_id = auth.uid()), 0)
$$;

-- ---------- Доступ підтримки до даних дитини (лише з дозволу батьків) ----------
create or replace function public.parent_support_access(p_hours int)
returns json language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  update public.profiles
  set support_until = case when coalesce(p_hours, 0) > 0 then now() + make_interval(hours => least(p_hours, 72)) end
  where id = auth.uid();
  return json_build_object('ok', true);
end $$;

-- ---------- Продажі: промокод покупцю і підтвердження ----------
create table if not exists public.sales (
  id            bigserial primary key,
  buyer_email   text not null,
  tier          text not null check (tier in ('premium', 'plus')),
  months        int  not null check (months in (1, 12)),
  price_uah     int  not null,
  promo_code    text not null references public.promo_codes on delete restrict,
  status        text not null default 'created' check (status in ('created', 'delivered', 'confirmed', 'not_received')),
  reason        text,
  created_by    uuid references auth.users on delete set null,
  seller_email  text,
  created_at    timestamptz not null default now(),
  delivered_at  timestamptz,
  answered_at   timestamptz
);
alter table public.sales enable row level security;
revoke all on table public.sales from anon, authenticated;

create or replace function public._random_code(p_prefix text)
returns text language sql volatile security definer set search_path = public, extensions as $$
  select p_prefix || '-' || upper(substr(encode(gen_random_bytes(6), 'hex'), 1, 4)) || '-' || upper(substr(encode(gen_random_bytes(6), 'hex'), 1, 4))
$$;

create or replace function public.staff_create_sale(p_email text, p_tier text, p_months int)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_code  text;
  v_price int;
  v_id    bigint;
begin
  perform public._require_staff(array['sales']);
  if coalesce(trim(p_email), '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return json_build_object('error', 'bad_email'); end if;
  if p_tier not in ('premium', 'plus') or p_months not in (1, 12) then return json_build_object('error', 'bad_plan'); end if;
  loop
    v_code := public._random_code(case p_tier when 'plus' then 'PLUS' else 'PREM' end);
    exit when not exists (select 1 from public.promo_codes where code = v_code);
  end loop;
  v_price := public._price(p_tier, p_months);
  insert into public.promo_codes (code, days, max_uses, tier, note)
  values (v_code, case when p_months = 12 then 365 else 30 end, 1, p_tier, 'Продаж: ' || lower(trim(p_email)));
  insert into public.sales (buyer_email, tier, months, price_uah, promo_code, created_by, seller_email)
  values (lower(trim(p_email)), p_tier, p_months, v_price, v_code, auth.uid(), (select email from public.staff where user_id = auth.uid()))
  returning id into v_id;
  perform public._audit('create_sale', json_build_object('sale', v_id, 'email', lower(trim(p_email)), 'tier', p_tier, 'months', p_months, 'price', v_price)::jsonb);
  return json_build_object('ok', true, 'id', v_id, 'code', v_code, 'price', v_price);
end $$;

create or replace function public.staff_mark_delivered(p_id bigint)
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array['sales']);
  update public.sales set status = 'delivered', delivered_at = now()
  where id = p_id and status = 'created';
  if not found then return json_build_object('error', 'not_found'); end if;
  perform public._audit('sale_delivered', json_build_object('sale', p_id)::jsonb);
  return json_build_object('ok', true);
end $$;

create or replace function public.staff_list_sales(p_limit int)
returns json language plpgsql security definer set search_path = public as $$
declare v_role text := public._require_staff(array['sales']);
begin
  return coalesce((
    select json_agg(row_to_json(x) order by x.id desc) from (
      select s.id, s.buyer_email, s.tier, s.months, s.price_uah, s.promo_code, s.status, s.reason,
             s.seller_email, s.created_at, s.delivered_at, s.answered_at,
             (select used from public.promo_codes where code = s.promo_code) as used
      from public.sales s
      where v_role = 'owner' or s.created_by = auth.uid()
      order by s.id desc limit least(coalesce(p_limit, 100), 500)
    ) x), '[]');
end $$;

-- Покупці, яким продажі вже передали промокод: «ми отримали доступ?»
create or replace function public.parent_pending_sales()
returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', s.id, 'tier', s.tier, 'months', s.months, 'delivered_at', s.delivered_at)), '[]')
  from public.sales s
  where s.status = 'delivered'
    and s.buyer_email = lower((select email from auth.users where id = auth.uid()))
$$;

create or replace function public.parent_confirm_sale(p_id bigint, p_received boolean, p_reason text)
returns json language plpgsql security definer set search_path = public as $$
declare v_sale public.sales;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select * into v_sale from public.sales
  where id = p_id and status = 'delivered'
    and buyer_email = lower((select email from auth.users where id = auth.uid()));
  if not found then return json_build_object('error', 'not_found'); end if;
  update public.sales
  set status = case when p_received then 'confirmed' else 'not_received' end,
      reason = left(nullif(trim(p_reason), ''), 500), answered_at = now()
  where id = p_id;
  if not p_received then
    perform public._post_message(auth.uid(), false, null, true,
      'Не отримав(ла) доступ за покупкою №' || p_id || ' (' || case v_sale.tier when 'plus' then 'Преміум+' else 'Преміум' end || ', ' ||
      case when v_sale.months = 12 then 'рік' else 'місяць' end || ').' ||
      coalesce(' Причина: ' || nullif(trim(p_reason), ''), ''), true);
  end if;
  return json_build_object('ok', true);
end $$;

-- Ввести промокод: + тариф Преміум+ і автоматичне підтвердження покупки
create or replace function public.parent_redeem_promo(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_promo public.promo_codes;
  v_code  text := upper(trim(coalesce(p_code, '')));
  v_until timestamptz;
  v_tier  text;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select * into v_promo from public.promo_codes where code = v_code for update;
  if not found or (v_promo.expires_at is not null and v_promo.expires_at < now()) then
    return json_build_object('error', 'bad_code');
  end if;
  if exists (select 1 from public.promo_redemptions where code = v_code and parent_id = auth.uid()) then
    return json_build_object('error', 'already');
  end if;
  if v_promo.used >= v_promo.max_uses then return json_build_object('error', 'used_up'); end if;
  insert into public.promo_redemptions (code, parent_id) values (v_code, auth.uid());
  update public.promo_codes set used = used + 1 where code = v_code;
  update public.profiles
  set tier = case when v_promo.tier = 'plus' or (tier = 'plus' and premium_until > now()) then 'plus' else 'premium' end,
      premium_until = greatest(coalesce(premium_until, now()), now()) + make_interval(days => v_promo.days)
  where id = auth.uid()
  returning premium_until, tier into v_until, v_tier;
  update public.sales set status = 'confirmed', answered_at = now()
  where promo_code = v_code and status in ('created', 'delivered', 'not_received');
  return json_build_object('ok', true, 'premium_until', v_until, 'days', v_promo.days, 'tier', v_tier);
end $$;

-- ---------- Промокоди: продажі й власник ----------
create or replace function public.staff_create_promo(p_code text, p_days int, p_max_uses int, p_tier text, p_note text)
returns json language plpgsql security definer set search_path = public as $$
declare v_code text := upper(trim(coalesce(p_code, '')));
begin
  perform public._require_staff(array['sales']);
  if v_code !~ '^[A-Z0-9-]{4,30}$' then return json_build_object('error', 'bad_code'); end if;
  if coalesce(p_days, 0) not between 1 and 730 or coalesce(p_max_uses, 0) not between 1 and 10000 then
    return json_build_object('error', 'bad_numbers');
  end if;
  if p_tier not in ('premium', 'plus') then return json_build_object('error', 'bad_plan'); end if;
  if exists (select 1 from public.promo_codes where code = v_code) then return json_build_object('error', 'exists'); end if;
  insert into public.promo_codes (code, days, max_uses, tier, note) values (v_code, p_days, p_max_uses, p_tier, left(p_note, 200));
  perform public._audit('create_promo', json_build_object('code', v_code, 'days', p_days, 'max_uses', p_max_uses, 'tier', p_tier)::jsonb);
  return json_build_object('ok', true, 'code', v_code);
end $$;

create or replace function public.staff_list_promos()
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array['sales']);
  return coalesce((select json_agg(row_to_json(p) order by p.created_at desc)
                   from (select code, days, max_uses, used, tier, note, created_at from public.promo_codes
                         order by created_at desc limit 300) p), '[]');
end $$;

-- ---------- Статистика і заробіток ----------
create or replace function public.staff_stats()
returns json language plpgsql security definer set search_path = public as $$
declare v_role text := public._require_staff(array['sales', 'support']);
begin
  return json_build_object(
    'parents', (select count(*) from public.profiles),
    'children', (select count(*) from public.children where parent_id is not null),
    'premium', (select count(*) from public.profiles where premium_until > now() and tier = 'premium'),
    'plus', (select count(*) from public.profiles where premium_until > now() and tier = 'plus'),
    'new_week', (select count(*) from public.profiles where created_at > now() - interval '7 days'),
    'open_chats', (select count(*) from public.support_threads where status = 'open'),
    'flagged_chats', (select count(*) from public.support_threads where status = 'open' and flagged),
    -- Гроші бачать лише власник і продажі (продажі — лише свої)
    'revenue', case when v_role in ('owner', 'sales') then json_build_object(
      'total', (select coalesce(sum(price_uah), 0) from public.sales where status <> 'not_received' and (v_role = 'owner' or created_by = auth.uid())),
      'this_month', (select coalesce(sum(price_uah), 0) from public.sales where status <> 'not_received'
                       and created_at >= date_trunc('month', now()) and (v_role = 'owner' or created_by = auth.uid())),
      'confirmed', (select coalesce(sum(price_uah), 0) from public.sales where status = 'confirmed' and (v_role = 'owner' or created_by = auth.uid())),
      'problems', (select count(*) from public.sales where status = 'not_received' and (v_role = 'owner' or created_by = auth.uid())),
      'by_month', (select coalesce(json_agg(json_build_object('month', m, 'sum', s) order by m desc), '[]') from (
                     select to_char(date_trunc('month', created_at), 'YYYY-MM') m, sum(price_uah) s from public.sales
                     where status <> 'not_received' and (v_role = 'owner' or created_by = auth.uid())
                     group by 1 order by 1 desc limit 12) t),
      'by_seller', case when v_role = 'owner' then (select coalesce(json_agg(json_build_object('seller', seller_email, 'sum', s, 'count', c)), '[]') from (
                     select coalesce(seller_email, '—') seller_email, sum(price_uah) s, count(*) c from public.sales
                     where status <> 'not_received' group by 1 order by 2 desc) t) end
    ) end
  );
end $$;

-- ---------- Чати для підтримки ----------
create or replace function public.staff_threads()
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array['support']);
  return coalesce((select json_agg(row_to_json(t) order by t.status, t.flagged desc, t.updated_at desc) from (
    select th.parent_id, th.status, th.flagged, th.staff_unread, th.updated_at,
           (select email from auth.users where id = th.parent_id) as email,
           (select name from public.profiles where id = th.parent_id) as name,
           (select body from public.support_messages where parent_id = th.parent_id order by id desc limit 1) as last
    from public.support_threads th order by th.updated_at desc limit 200) t), '[]');
end $$;

create or replace function public.staff_thread_messages(p_parent uuid)
returns json language plpgsql security definer set search_path = public as $$
declare v json;
begin
  perform public._require_staff(array['support']);
  select coalesce(json_agg(json_build_object('id', id, 'from_staff', from_staff, 'staff_name', staff_name,
                                             'system', system, 'body', body, 'created_at', created_at) order by id), '[]')
    into v from public.support_messages where parent_id = p_parent;
  update public.support_threads set staff_unread = 0 where parent_id = p_parent;
  return v;
end $$;

create or replace function public.staff_reply(p_parent uuid, p_body text)
returns json language plpgsql security definer set search_path = public as $$
declare v_name text;
begin
  perform public._require_staff(array['support']);
  if coalesce(trim(p_body), '') = '' then return json_build_object('error', 'empty'); end if;
  select coalesce(nullif(name, ''), 'Підтримка') into v_name from public.staff where user_id = auth.uid();
  perform public._post_message(p_parent, true, v_name, false, p_body, false);
  perform public._audit('chat_reply', json_build_object('parent', p_parent)::jsonb);
  return json_build_object('ok', true);
end $$;

create or replace function public.staff_close_thread(p_parent uuid)
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array['support']);
  update public.support_threads set status = 'closed', flagged = false, staff_unread = 0 where parent_id = p_parent;
  perform public._audit('chat_close', json_build_object('parent', p_parent)::jsonb);
  return json_build_object('ok', true);
end $$;

-- ---------- Пошук батьків (підтримка): лише необхідне ----------
create or replace function public.staff_find_parent(p_email text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid; v json;
begin
  perform public._require_staff(array['support']);
  select id into v_id from auth.users where email = lower(trim(p_email));
  if v_id is null then return json_build_object('error', 'not_found'); end if;
  perform public._audit('find_parent', json_build_object('email', lower(trim(p_email)))::jsonb);
  select json_build_object(
    'id', p.id, 'email', lower(trim(p_email)), 'name', p.name, 'role', p.role, 'created_at', p.created_at,
    'tier', coalesce(public._tier(p.id), 'free'), 'premium_until', p.premium_until,
    'support_access', p.support_until > now(), 'support_until', case when p.support_until > now() then p.support_until end,
    'children', coalesce((select json_agg(json_build_object(
        'name', c.name, 'device', c.device_model, 'last_seen', c.last_seen, 'protection_ok', c.protection_ok, 'battery', c.battery))
      from public.children c where c.parent_id = p.id), '[]')
  ) into v from public.profiles p where p.id = v_id;
  return v;
end $$;

-- Налаштування дітей — лише коли батьки дали доступ підтримці
create or replace function public.staff_child_details(p_parent uuid)
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array['support']);
  if not coalesce((select support_until > now() from public.profiles where id = p_parent), false) then
    return json_build_object('error', 'no_access');
  end if;
  perform public._audit('view_child_settings', json_build_object('parent', p_parent)::jsonb);
  return coalesce((select json_agg(json_build_object(
    'name', c.name, 'device', c.device_model, 'locked', c.locked, 'daily_limit_min', c.daily_limit_min,
    'weekly_limits', c.weekly_limits, 'night_enabled', c.night_enabled, 'night', to_char(c.night_start, 'HH24:MI') || '–' || to_char(c.night_end, 'HH24:MI'),
    'school_enabled', c.school_enabled, 'school', to_char(c.school_start, 'HH24:MI') || '–' || to_char(c.school_end, 'HH24:MI'),
    'approve_installs', c.approve_installs, 'protection_ok', c.protection_ok, 'last_seen', c.last_seen,
    'blocked_apps', (select count(*) from public.child_apps a where a.child_id = c.id and a.blocked),
    'limited_apps', (select count(*) from public.child_apps a where a.child_id = c.id and a.limit_min is not null),
    'sites', (select count(*) from public.blocked_sites b where b.child_id = c.id)))
    from public.children c where c.parent_id = p_parent), '[]');
end $$;

-- Продовжити Преміум (підтримка — до 30 днів, власник — будь-скільки)
create or replace function public.staff_extend_premium(p_parent uuid, p_days int, p_tier text)
returns json language plpgsql security definer set search_path = public as $$
declare v_role text := public._require_staff(array['support']); v_until timestamptz;
begin
  if p_tier not in ('premium', 'plus') then return json_build_object('error', 'bad_plan'); end if;
  if coalesce(p_days, 0) < 1 or (v_role <> 'owner' and p_days > 30) or p_days > 730 then
    return json_build_object('error', 'too_many_days');
  end if;
  update public.profiles
  set tier = p_tier, premium_until = greatest(coalesce(premium_until, now()), now()) + make_interval(days => p_days)
  where id = p_parent returning premium_until into v_until;
  if v_until is null then return json_build_object('error', 'not_found'); end if;
  perform public._audit('extend_premium', json_build_object('parent', p_parent, 'days', p_days, 'tier', p_tier)::jsonb);
  return json_build_object('ok', true, 'premium_until', v_until);
end $$;

-- ---------- Працівники (лише власник) ----------
create or replace function public.staff_list()
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array['owner']);
  return coalesce((select json_agg(json_build_object('user_id', user_id, 'email', email, 'name', name, 'role', role,
                                                     'active', active, 'created_at', created_at) order by created_at) from public.staff), '[]');
end $$;

create or replace function public.staff_add(p_email text, p_role text, p_name text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  perform public._require_staff(array['owner']);
  if p_role not in ('sales', 'support') then return json_build_object('error', 'bad_role'); end if;
  select id into v_id from auth.users where email = lower(trim(p_email));
  if v_id is null then return json_build_object('error', 'no_account'); end if;
  insert into public.staff (user_id, email, name, role, active, added_by)
  values (v_id, lower(trim(p_email)), left(coalesce(p_name, ''), 60), p_role, true, auth.uid())
  on conflict (user_id) do update set role = excluded.role, name = excluded.name, active = true
  where public.staff.role <> 'owner';
  perform public._audit('staff_add', json_build_object('email', lower(trim(p_email)), 'role', p_role)::jsonb);
  return json_build_object('ok', true);
end $$;

create or replace function public.staff_set_active(p_user uuid, p_active boolean)
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array['owner']);
  if p_user = auth.uid() then return json_build_object('error', 'self'); end if;
  update public.staff set active = p_active where user_id = p_user and role <> 'owner';
  perform public._audit(case when p_active then 'staff_enable' else 'staff_disable' end, json_build_object('user', p_user)::jsonb);
  return json_build_object('ok', true);
end $$;

create or replace function public.staff_audit_log(p_limit int)
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array['owner']);
  return coalesce((select json_agg(row_to_json(a) order by a.id desc) from (
    select id, staff_email, action, details, created_at from public.staff_audit
    order by id desc limit least(coalesce(p_limit, 200), 1000)) a), '[]');
end $$;

-- ---------- Завдання (Преміум+) ----------
create table if not exists public.tasks (
  id              bigserial primary key,
  child_id        uuid not null references public.children on delete cascade,
  title           text not null check (length(title) between 1 and 120),
  reward_minutes  int  not null check (reward_minutes between 5 and 240),
  reward_package  text,
  reward_label    text,
  status          text not null default 'open' check (status in ('open', 'done', 'approved', 'rejected')),
  child_seen      boolean not null default true,
  created_at      timestamptz not null default now(),
  done_at         timestamptz,
  resolved_at     timestamptz
);
create index if not exists tasks_child_idx on public.tasks (child_id, status);
alter table public.tasks enable row level security;
drop policy if exists "own child tasks" on public.tasks;
create policy "own child tasks" on public.tasks
  for select using (exists (select 1 from public.children c where c.id = child_id and c.parent_id = auth.uid()));
grant select on table public.tasks to authenticated;
grant usage, select on all sequences in schema public to authenticated;

create or replace function public.parent_create_task(p_child uuid, p_title text, p_minutes int, p_package text, p_label text)
returns json language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not exists (select 1 from public.children where id = p_child and parent_id = auth.uid()) then
    return json_build_object('error', 'not_your_child');
  end if;
  if coalesce(public._tier(auth.uid()), 'free') <> 'plus' then return json_build_object('error', 'need_plus'); end if;
  if coalesce(trim(p_title), '') = '' then return json_build_object('error', 'no_title'); end if;
  insert into public.tasks (child_id, title, reward_minutes, reward_package, reward_label)
  values (p_child, left(trim(p_title), 120), greatest(5, least(coalesce(p_minutes, 30), 240)), nullif(p_package, ''), left(nullif(p_label, ''), 100))
  returning id into v_id;
  return json_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.parent_task_review(p_id bigint, p_approve boolean)
returns json language plpgsql security definer set search_path = public as $$
declare v_task public.tasks;
begin
  select t.* into v_task from public.tasks t join public.children c on c.id = t.child_id
  where t.id = p_id and c.parent_id = auth.uid() and t.status = 'done';
  if not found then return json_build_object('error', 'not_found'); end if;
  update public.tasks set status = case when p_approve then 'approved' else 'rejected' end,
                          resolved_at = now(), child_seen = false
  where id = p_id;
  if p_approve then
    if v_task.reward_package is null then
      update public.children
      set free_until = greatest(coalesce(free_until, now()), now()) + make_interval(mins => v_task.reward_minutes)
      where id = v_task.child_id;
    else
      update public.child_apps
      set free_until = greatest(coalesce(free_until, now()), now()) + make_interval(mins => v_task.reward_minutes)
      where child_id = v_task.child_id and package = v_task.reward_package;
    end if;
  end if;
  return json_build_object('ok', true);
end $$;

create or replace function public.parent_delete_task(p_id bigint)
returns json language plpgsql security definer set search_path = public as $$
begin
  delete from public.tasks t using public.children c
  where t.id = p_id and c.id = t.child_id and c.parent_id = auth.uid();
  return json_build_object('ok', true);
end $$;

create or replace function public.child_task_done(p_token text, p_id bigint)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid := public._child_by_token(p_token);
begin
  if v_id is null then return json_build_object('error', 'unknown_device'); end if;
  update public.tasks set status = 'done', done_at = now()
  where id = p_id and child_id = v_id and status in ('open', 'rejected');
  if not found then return json_build_object('error', 'not_found'); end if;
  return json_build_object('ok', true);
end $$;

-- ---------- Правила для телефону: + завдання і тариф ----------
create or replace function public.child_poll(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_res   jsonb;
  v_id    uuid := public._child_by_token(p_token);
  v_tier  text;
  v_tasks json;
  v_done  json;
begin
  v_res := public._child_poll_core(p_token)::jsonb;
  if v_id is null or v_res ? 'error' then return v_res::json; end if;
  v_tier := coalesce(public._tier((select parent_id from public.children where id = v_id)), 'free');
  v_res := v_res || jsonb_build_object('premium', v_tier <> 'free', 'plus', v_tier = 'plus');
  if v_tier = 'free' then v_res := v_res || jsonb_build_object('approve_installs', false); end if;

  select coalesce(json_agg(json_build_object('id', t.id, 'title', t.title, 'minutes', t.reward_minutes,
                                             'package', t.reward_package, 'label', t.reward_label, 'status', t.status) order by t.id desc), '[]')
    into v_tasks
  from public.tasks t
  where t.child_id = v_id and (t.status in ('open', 'done', 'rejected') or t.resolved_at > now() - interval '1 day');

  select coalesce(json_agg(json_build_object('title', t.title, 'minutes', t.reward_minutes, 'label', t.reward_label,
                                             'approved', t.status = 'approved')), '[]')
    into v_done
  from public.tasks t where t.child_id = v_id and not t.child_seen;
  update public.tasks set child_seen = true where child_id = v_id and not child_seen;

  return (v_res || jsonb_build_object('tasks', v_tasks, 'task_answers', v_done))::json;
end $$;

-- ---------- Доступи ----------
revoke all on function public.staff_me() from public;
revoke all on function public.staff_create_sale(text, text, int) from public;
revoke all on function public.staff_mark_delivered(bigint) from public;
revoke all on function public.staff_list_sales(int) from public;
revoke all on function public.staff_create_promo(text, int, int, text, text) from public;
revoke all on function public.staff_list_promos() from public;
revoke all on function public.staff_stats() from public;
revoke all on function public.staff_threads() from public;
revoke all on function public.staff_thread_messages(uuid) from public;
revoke all on function public.staff_reply(uuid, text) from public;
revoke all on function public.staff_close_thread(uuid) from public;
revoke all on function public.staff_find_parent(text) from public;
revoke all on function public.staff_child_details(uuid) from public;
revoke all on function public.staff_extend_premium(uuid, int, text) from public;
revoke all on function public.staff_list() from public;
revoke all on function public.staff_add(text, text, text) from public;
revoke all on function public.staff_set_active(uuid, boolean) from public;
revoke all on function public.staff_audit_log(int) from public;
revoke all on function public.parent_send_message(text) from public;
revoke all on function public.parent_messages() from public;
revoke all on function public.parent_unread() from public;
revoke all on function public.parent_support_access(int) from public;
revoke all on function public.parent_pending_sales() from public;
revoke all on function public.parent_confirm_sale(bigint, boolean, text) from public;
revoke all on function public.parent_create_task(uuid, text, int, text, text) from public;
revoke all on function public.parent_task_review(bigint, boolean) from public;
revoke all on function public.parent_delete_task(bigint) from public;
revoke all on function public.child_task_done(text, bigint) from public;
revoke all on function public._random_code(text) from public, anon, authenticated;

grant execute on function public.staff_me() to authenticated;
grant execute on function public.staff_create_sale(text, text, int) to authenticated;
grant execute on function public.staff_mark_delivered(bigint) to authenticated;
grant execute on function public.staff_list_sales(int) to authenticated;
grant execute on function public.staff_create_promo(text, int, int, text, text) to authenticated;
grant execute on function public.staff_list_promos() to authenticated;
grant execute on function public.staff_stats() to authenticated;
grant execute on function public.staff_threads() to authenticated;
grant execute on function public.staff_thread_messages(uuid) to authenticated;
grant execute on function public.staff_reply(uuid, text) to authenticated;
grant execute on function public.staff_close_thread(uuid) to authenticated;
grant execute on function public.staff_find_parent(text) to authenticated;
grant execute on function public.staff_child_details(uuid) to authenticated;
grant execute on function public.staff_extend_premium(uuid, int, text) to authenticated;
grant execute on function public.staff_list() to authenticated;
grant execute on function public.staff_add(text, text, text) to authenticated;
grant execute on function public.staff_set_active(uuid, boolean) to authenticated;
grant execute on function public.staff_audit_log(int) to authenticated;
grant execute on function public.parent_send_message(text) to authenticated;
grant execute on function public.parent_messages() to authenticated;
grant execute on function public.parent_unread() to authenticated;
grant execute on function public.parent_support_access(int) to authenticated;
grant execute on function public.parent_pending_sales() to authenticated;
grant execute on function public.parent_confirm_sale(bigint, boolean, text) to authenticated;
grant execute on function public.parent_create_task(uuid, text, int, text, text) to authenticated;
grant execute on function public.parent_task_review(bigint, boolean) to authenticated;
grant execute on function public.parent_delete_task(bigint) to authenticated;
grant execute on function public.parent_plan() to authenticated;
grant execute on function public.parent_claim(text) to authenticated;
grant execute on function public.parent_redeem_promo(text) to authenticated;
grant execute on function public.child_task_done(text, bigint) to anon, authenticated;
grant execute on function public.child_poll(text) to anon, authenticated;

notify pgrst, 'reload schema';

-- -------------------------------------------------------------
-- ЗРОБИТИ СЕБЕ ВЛАСНИКОМ (один раз, після того як зареєструєтеся на сайті цією поштою):
--   insert into public.staff (user_id, email, name, role)
--   select id, email, 'Вадим', 'owner' from auth.users where email = 'pidkrylom.app@gmail.com';
-- -------------------------------------------------------------


-- =============================================================
-- Під Крилом — оновлення 10: вхід у панель працівників без Google Authenticator
-- (лише email і пароль). Решта захисту без змін: ролі, журнал дій,
-- автовихід, доступ до даних дітей лише з дозволу батьків.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

create or replace function public._staff_role()
returns text language sql stable security definer set search_path = public as $$
  select s.role from public.staff s
  where s.user_id = auth.uid() and s.active
$$;
revoke all on function public._staff_role() from public, anon, authenticated;

create or replace function public.staff_me()
returns json language sql stable security definer set search_path = public as $$
  select json_build_object('role', s.role, 'name', s.name, 'email', s.email, 'aal2', true)
  from public.staff s where s.user_id = auth.uid() and s.active
$$;
grant execute on function public.staff_me() to authenticated;

notify pgrst, 'reload schema';


-- =============================================================
-- Під Крилом — оновлення 11: одноразові коди для працівників
-- Власник пише код у SQL, працівник вводить його на admin.html
-- замість пароля, і сайт просить створити свій пароль.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

create table if not exists public.staff_invites (
  code        text primary key,
  email       text not null,
  role        text not null check (role in ('owner', 'sales', 'support')),
  name        text not null default '',
  expires_at  timestamptz not null default now() + interval '7 days',
  used_at     timestamptz,
  attempts    int not null default 0,
  created_at  timestamptz not null default now()
);
alter table public.staff_invites enable row level security;  -- без політик: читати не може ніхто
revoke all on table public.staff_invites from anon, authenticated;

-- Коди й пошта зберігаються в єдиному вигляді
create or replace function public._norm_invite()
returns trigger language plpgsql as $$
begin
  new.code := upper(trim(new.code));
  new.email := lower(trim(new.email));
  return new;
end $$;
drop trigger if exists staff_invites_norm on public.staff_invites;
create trigger staff_invites_norm before insert or update on public.staff_invites
  for each row execute function public._norm_invite();

-- Сайт перевіряє: це одноразовий код? (5 неправильних спроб — і код блокується)
create or replace function public.staff_invite_check(p_email text, p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare v public.staff_invites;
begin
  select * into v from public.staff_invites
  where email = lower(trim(p_email)) and used_at is null and expires_at > now()
  order by created_at desc limit 1;
  if not found then return json_build_object('error', 'bad'); end if;
  if v.attempts >= 5 then return json_build_object('error', 'locked'); end if;
  if v.code <> upper(trim(coalesce(p_code, ''))) then
    update public.staff_invites set attempts = attempts + 1 where code = v.code;
    return json_build_object('error', 'bad');
  end if;
  return json_build_object('ok', true, 'role', v.role, 'name', v.name,
                           'exists', exists (select 1 from auth.users where email = v.email));
end $$;

-- Після створення пароля: працівник отримує свою роль, код згорає
create or replace function public.staff_invite_redeem(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v       public.staff_invites;
  v_email text := lower((select email from auth.users where id = auth.uid()));
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select * into v from public.staff_invites
  where code = upper(trim(coalesce(p_code, ''))) and email = v_email and used_at is null and expires_at > now() and attempts < 5
  for update;
  if not found then return json_build_object('error', 'bad'); end if;
  insert into public.staff (user_id, email, name, role, active)
  values (auth.uid(), v_email, v.name, v.role, true)
  on conflict (user_id) do update set role = excluded.role, name = excluded.name, active = true;
  update public.staff_invites set used_at = now() where code = v.code;
  insert into public.staff_audit (staff_id, staff_email, action, details)
  values (auth.uid(), v_email, 'invite_used', json_build_object('role', v.role)::jsonb);
  return json_build_object('ok', true, 'role', v.role);
end $$;

revoke all on function public.staff_invite_check(text, text) from public;
revoke all on function public.staff_invite_redeem(text) from public;
grant execute on function public.staff_invite_check(text, text) to anon, authenticated;
grant execute on function public.staff_invite_redeem(text) to authenticated;

notify pgrst, 'reload schema';

-- -------------------------------------------------------------
-- ЯК ДАТИ ОДНОРАЗОВИЙ КОД (окремим запитом у SQL Editor):
--
--   insert into public.staff_invites (email, code, role, name)
--   values ('pidkrylom.app@gmail.com', 'VADYM-7Q2K-9P', 'owner', 'Вадим');
--
-- email  — пошта людини; code — придумайте складний (8+ символів);
-- role   — 'owner' (власник), 'sales' (продажі) або 'support' (підтримка);
-- name   — ім'я. Код діє 7 днів і лише один раз.
-- Людина відкриває /admin.html, вводить пошту і цей код у поле «Пароль»,
-- а сайт попросить створити свій пароль.
-- -------------------------------------------------------------
