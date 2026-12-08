-- =============================================================
-- Під Крилом — оновлення 13
-- Тестова оплата 1 ⭐ для власника (дає 1 день Преміуму, бот одразу повертає зірку).
-- Як запустити: Supabase → SQL Editor → New query → вставити весь файл → Run
-- =============================================================

create or replace function public._tg_stars(p_tier text, p_months int)
returns int language sql immutable as $$
  select case
    when p_tier = 'plus'    and p_months = 12 then 1499
    when p_tier = 'plus'    and p_months = 1  then 190
    when p_tier = 'premium' and p_months = 12 then 999
    when p_tier = 'premium' and p_months = 1  then 125
    when p_tier = 'premium' and p_months = 0  then 1      -- тест
  end
$$;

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
                      + case p_months when 12 then interval '365 days' when 0 then interval '1 day' else interval '30 days' end
  where id = v_parent
  returning premium_until, tier into v_until, v_tier;
  return json_build_object('ok', true, 'premium_until', v_until, 'tier', v_tier);
end $$;
revoke all on function public.tg_paid(bigint, text, text, int, int) from public, anon, authenticated;
grant execute on function public.tg_paid(bigint, text, text, int, int) to service_role;

-- Тестові оплати не рахуються в заробітку
create or replace function public.staff_stars()
returns json language plpgsql security definer set search_path = public as $$
begin
  perform public._require_staff(array[]::text[]);
  return json_build_object(
    'total', (select coalesce(sum(stars), 0) from public.tg_payments where months > 0),
    'this_month', (select coalesce(sum(stars), 0) from public.tg_payments where months > 0 and created_at >= date_trunc('month', now())),
    'count', (select count(*) from public.tg_payments where months > 0),
    'last', (select coalesce(json_agg(row_to_json(t)), '[]') from (
      select p.created_at, p.tier, p.months, p.stars, u.email
      from public.tg_payments p left join auth.users u on u.id = p.parent_id
      where p.months > 0
      order by p.created_at desc limit 20) t));
end $$;
revoke all on function public.staff_stars() from public, anon;
grant execute on function public.staff_stars() to authenticated;

notify pgrst, 'reload schema';
