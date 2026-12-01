-- Migration 022: an unfinished-test draft is removed as soon as its session is finished
-- (submitted, discarded, timed out or closed by the server), so a finished test can never
-- come back as "You have an unfinished test".

create or replace function private.drop_finished_drafts()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.test_drafts where session_id = new.id;
  return null;
end $$;
revoke all on function private.drop_finished_drafts() from public, anon, authenticated;

drop trigger if exists sessions_drop_finished_drafts on public.sessions;
create trigger sessions_drop_finished_drafts
  after update of finished_at on public.sessions
  for each row when (old.finished_at is null and new.finished_at is not null)
  execute function private.drop_finished_drafts();

-- One-time clean-up of drafts already left behind by finished sessions.
delete from public.test_drafts d using public.sessions s
 where s.id = d.session_id and s.finished_at is not null;
