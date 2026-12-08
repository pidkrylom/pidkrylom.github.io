-- =============================================================
-- Під Крилом — оновлення 12
-- Оплата Преміуму зірками Telegram через бота @Pid_Krylom_bot.
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

-- Ціни в зірках
create or replace function public._tg_stars(p_tier text, p_months int)
returns int language sql immutable as $$
  select case
    when p_tier = 'plus'    and p_months = 12 then 1499
    when p_tier = 'plus'    and p_months = 1  then 190
    when p_tier = 'premium' and p_months = 12 then 999
    when p_tier = 'premium' and p_months = 1  then 125
  end
$$;

-- Одноразові посилання «кабінет → бот» (живуть 1 день)
create table if not exists public.tg_link_tokens (
  token      text primary key,
  parent_id  uuid not null references auth.users on delete cascade,
  expires_at timestamptz not null default now() + interval '1 day'
);
-- Хто в Telegram до якого акаунта батьків прив'язаний
create table if not exists public.tg_users (
  tg_id      bigint primary key,
  parent_id  uuid not null references auth.users on delete cascade,
  username   text,
  linked_at  timestamptz not null default now()
);
-- Оплати зірками
create table if not exists public.tg_payments (
  charge_id  text primary key,
  tg_id      bigint not null,
  parent_id  uuid references auth.users on delete set null,
  tier       text not null,
  months     int  not null,
  stars      int  not null,
  created_at timestamptz not null default now()
);
alter table public.tg_link_tokens enable row level security;
alter table public.tg_users       enable row level security;
alter table public.tg_payments    enable row level security;
revoke all on table public.tg_link_tokens, public.tg_users, public.tg_payments from anon, authenticated;

-- ---------- Для батьків (сайт) ----------
create or replace function public.parent_tg_link()
returns json language plpgsql security definer set search_path = public as $$
declare v_token text := replace(gen_random_uuid()::text, '-', '');
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  delete from public.tg_link_tokens where parent_id = auth.uid() or expires_at < now();
  insert into public.tg_link_tokens (token, parent_id) values (v_token, auth.uid());
  return json_build_object('token', v_token);
end $$;
revoke all on function public.parent_tg_link() from public, anon;
grant execute on function public.parent_tg_link() to authenticated;

-- ---------- Для бота (лише з сервера, ключ service_role) ----------
create or replace function public._tg_info(p_parent uuid)
returns json language sql stable security definer set search_path = public as $$
  select json_build_object(
    'linked', true,
    'name', p.name,
    'email', (select regexp_replace(u.email, '^(.{2})[^@]*', '\1***') from auth.users u where u.id = p.id),
    'tier', coalesce(public._tier(p.id), 'free'),
    'premium_until', case when p.premium_until > now() then p.premium_until end)
  from public.profiles p where p.id = p_parent
$$;

create or replace function public.tg_link(p_token text, p_tg bigint, p_username text)
returns json language plpgsql security definer set search_path = public as $$
declare v_parent uuid;
begin
  delete from public.tg_link_tokens where token = p_token and expires_at > now() returning parent_id into v_parent;
  if v_parent is null then return json_build_object('error', 'bad'); end if;
  insert into public.tg_users (tg_id, parent_id, username) values (p_tg, v_parent, left(p_username, 64))
  on conflict (tg_id) do update set parent_id = excluded.parent_id, username = excluded.username, linked_at = now();
  return public._tg_info(v_parent);
end $$;

create or replace function public.tg_whoami(p_tg bigint)
returns json language sql stable security definer set search_path = public as $$
  select coalesce((select public._tg_info(parent_id) from public.tg_users where tg_id = p_tg),
                  json_build_object('linked', false))
$$;

-- Перевірка перед оплатою: акаунт прив'язаний і ціна правильна
create or replace function public.tg_check(p_tg bigint, p_tier text, p_months int, p_stars int)
returns json language sql stable security definer set search_path = public as $$
  select case
    when not exists (select 1 from public.tg_users where tg_id = p_tg) then json_build_object('error', 'not_linked')
    when public._tg_stars(p_tier, p_months) is distinct from p_stars then json_build_object('error', 'bad_price')
    else json_build_object('ok', true) end
$$;

-- Оплата пройшла: додаємо Преміум (повторне повідомлення про ту саму оплату нічого не додає)
create or replace function public.tg_paid(p_tg bigint, p_charge text, p_tier text, p_months int, p_stars int)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_parent uuid;
  v_until  timestamptz;
  v_tier   text;
begin
  select parent_id into v_parent from public.tg_users where tg_id = p_tg;
  insert into public.tg_payments (charge_id, tg_id, parent_id, tier, months, stars)
  values (p_charge, p_tg, v_parent, p_tier, p_months, p_stars)
  on conflict (charge_id) do nothing;
  if not found then return json_build_object('ok', true, 'duplicate', true); end if;
  if v_parent is null then return json_build_object('error', 'not_linked'); end if;
  update public.profiles
  set tier = case when p_tier = 'plus' or (tier = 'plus' and premium_until > now()) then 'plus' else 'premium' end,
      premium_until = greatest(coalesce(premium_until, now()), now())
                      + case when p_months = 12 then interval '365 days' else interval '30 days' end
  where id = v_parent
  returning premium_until, tier into v_until, v_tier;
  return json_build_object('ok', true, 'premium_until', v_until, 'tier', v_tier);
end $$;

revoke all on function public._tg_info(uuid) from public, anon, authenticated;
revoke all on function public.tg_link(text, bigint, text) from public, anon, authenticated;
revoke all on function public.tg_whoami(bigint) from public, anon, authenticated;
revoke all on function public.tg_check(bigint, text, int, int) from public, anon, authenticated;
revoke all on function public.tg_paid(bigint, text, text, int, int) from public, anon, authenticated;
grant execute on function public.tg_link(text, bigint, text), public.tg_whoami(bigint),
  public.tg_check(bigint, text, int, int), public.tg_paid(bigint, text, text, int, int) to service_role;

-- ---------- Заробіток у зірках (лише власник) ----------
create or replace function public.staff_stars()
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array[]::text[]);
  return json_build_object(
    'total', (select coalesce(sum(stars), 0) from public.tg_payments),
    'this_month', (select coalesce(sum(stars), 0) from public.tg_payments where created_at >= date_trunc('month', now())),
    'count', (select count(*) from public.tg_payments),
    'last', (select coalesce(json_agg(row_to_json(t)), '[]') from (
      select p.created_at, p.tier, p.months, p.stars, u.email
      from public.tg_payments p left join auth.users u on u.id = p.parent_id
      order by p.created_at desc limit 20) t));
end $$;
revoke all on function public.staff_stars() from public, anon;
grant execute on function public.staff_stars() to authenticated;

notify pgrst, 'reload schema';
