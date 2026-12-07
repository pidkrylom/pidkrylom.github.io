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
