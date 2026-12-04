-- Migration 026: personal notices.
-- announcements.user_id: NULL = a normal notice (everyone, or one question set);
-- otherwise the notice belongs to that one user. Only that user can read it:
-- no other learner, and no admin.

alter table public.announcements
  add column if not exists user_id uuid references public.profiles(id) on delete cascade;
create index if not exists announcements_user_id_idx on public.announcements (user_id);

drop policy if exists "users read live announcements" on public.announcements;
create policy "users read live announcements" on public.announcements for select to authenticated
  using (
    case when user_id is not null
      then user_id = (select auth.uid())
           and show_from <= now() and (show_until is null or show_until > now())
      else ((show_from <= now()) and ((show_until is null) or (show_until > now()))
             and (set_id is null or set_id = any ((select private.my_sets())::smallint[])))
           or (select private.is_admin())
    end
  );

create or replace function private.unread_notices(p_uid uuid)
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from public.announcements a
   where a.show_from <= now() and (a.show_until is null or a.show_until > now())
     and (a.user_id is null or a.user_id = p_uid)
     and (a.set_id is null
          or exists (select 1 from public.set_access s where s.user_id = p_uid and s.set_id = a.set_id))
     and not exists (select 1 from public.notice_reads r where r.announcement_id = a.id and r.user_id = p_uid);
$$;
revoke all on function private.unread_notices(uuid) from public, anon, authenticated;
