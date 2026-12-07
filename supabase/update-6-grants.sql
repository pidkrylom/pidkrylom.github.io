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
