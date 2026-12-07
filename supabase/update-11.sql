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
