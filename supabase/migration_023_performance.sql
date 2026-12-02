-- Migration 023: performance.
-- 1. progress_stats checked "is admin?" once per progress row (about 10,000 rows) and could not
--    use the index on progress.user_id, so it read the whole table for every learner:
--    0.1–6 s per call. Now the check runs once and a learner reads only their own rows.
-- 2. my_pool(p_set): a learner's question pool (id, topic, type, last result, marked) for one set
--    in a single request, instead of up to 4 + 3 + 1 pages of 1,000 rows fetched one after another.
--    SECURITY INVOKER: the usual row-level rules decide what the caller can see.
-- 3. The admin-only delete/update rules evaluate the admin check once per statement.

create or replace function public.progress_stats()
returns table(user_id uuid, category_id bigint, answered integer, attempts integer, correct integer, due integer, last_answered timestamptz)
language sql stable security definer set search_path = public as $$
  with me as (select auth.uid() as uid, private.is_admin() as adm)
  select p.user_id, q.category_id, count(*)::int, sum(p.attempts)::int, sum(p.correct)::int,
         (count(*) filter (where p.due_at <= now()))::int, max(p.last_answered_at)
    from me, public.progress p join public.questions q on q.id = p.question_id
   where q.active and p.user_id = me.uid and not me.adm
   group by p.user_id, q.category_id
  union all
  select p.user_id, q.category_id, count(*)::int, sum(p.attempts)::int, sum(p.correct)::int,
         (count(*) filter (where p.due_at <= now()))::int, max(p.last_answered_at)
    from me, public.progress p join public.questions q on q.id = p.question_id
   where q.active and me.adm
   group by p.user_id, q.category_id;
$$;

create or replace function public.my_pool(p_set smallint)
returns json language sql stable security invoker set search_path = public as $$
  -- [question id, topic id, CS/CM, 0 unused | 1 last answer right | 2 last answer wrong, marked]
  select coalesce(json_agg(json_build_array(
           q.id, q.category_id, q.qtype,
           case when p.question_id is null then 0 when p.last_correct then 1 else 2 end,
           m.question_id is not null) order by q.id), '[]'::json)
    from public.questions q
    left join public.progress p on p.question_id = q.id and p.user_id = (select auth.uid())
    left join public.marks m on m.question_id = q.id and m.user_id = (select auth.uid())
   where q.active and q.set_id = p_set;
$$;
revoke all on function public.my_pool(smallint) from public, anon;
grant execute on function public.my_pool(smallint) to authenticated;

alter policy "admin manages allowlist" on public.allowed_users
  using ((select private.is_admin())) with check ((select private.is_admin()));
alter policy "admin deletes answers" on public.answers using ((select private.is_admin()));
alter policy "admin updates profiles" on public.profiles
  using ((select private.is_admin())) with check ((select private.is_admin()));
alter policy "admin resets progress" on public.progress using ((select private.is_admin()));
alter policy "admin deletes sessions" on public.sessions using ((select private.is_admin()));
