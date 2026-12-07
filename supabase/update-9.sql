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
