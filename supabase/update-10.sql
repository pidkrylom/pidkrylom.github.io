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
