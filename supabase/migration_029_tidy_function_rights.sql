-- 029: Security advisor tidy-up.
-- Signed-out visitors no longer get the right to call start_session (it already
-- refused them) or rls_auto_enable (Supabase's event-trigger helper that turns on
-- row level security for new tables; it still runs automatically as a trigger).
revoke execute on function public.start_session(text, text, integer, smallint) from public, anon;
revoke execute on function public.rls_auto_enable() from public, anon, authenticated;
