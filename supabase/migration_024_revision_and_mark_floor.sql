-- Migration 024
-- 1. Mock exams: a multi-answer (CM) question no longer scores below 0. Correct picks still
--    earn their share and wrong picks still take a share away, but the question's mark stops at 0.
--    Applies to answers given from now on; marks already saved are not changed.
-- 2. my_revision(p_set): for the signed-in learner, every question in the set they have missed
--    (answered wrong, or only partly right) at least once, in practice or in mock exams, with counts.
--    "Partly right" = a multi-answer question where some, but not all, correct options were picked
--    or a wrong option was added to correct ones. SECURITY INVOKER: own answers only (row rules).

create or replace function public.record_answer(p_question_id bigint, p_selected integer[], p_session_id bigint default null::bigint)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_key   int[];
  v_sel   int[];
  v_ok    boolean;
  v_box   int;
  v_days  int[] := array[0, 1, 3, 7, 14, 30];
  v_type  text;
  v_mode  text;
  v_mark  numeric;
  v_set   smallint;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  if not private.is_active() then raise exception 'Account is not active'; end if;

  select array(select x from unnest(coalesce(correct, array[correct_index])) x order by x), qtype, set_id
    into v_key, v_type, v_set
  from public.questions where id = p_question_id;
  if v_key is null then raise exception 'Question not found'; end if;
  if not (v_set = any (private.my_sets())) then raise exception 'Question not found'; end if;
  v_sel := array(select distinct x from unnest(coalesce(p_selected, '{}')) x order by x);
  v_ok := v_sel = v_key;

  select case when v_ok then least(coalesce(p.box, 0) + 1, 5) else 0 end into v_box
  from (select 1) d
  left join public.progress p on p.user_id = auth.uid() and p.question_id = p_question_id;

  insert into public.progress as p
    (user_id, question_id, attempts, correct, last_correct, box, due_at, last_answered_at)
  values
    (auth.uid(), p_question_id, 1, case when v_ok then 1 else 0 end, v_ok, v_box,
     now() + make_interval(days => v_days[v_box + 1]), now())
  on conflict (user_id, question_id) do update set
    attempts         = p.attempts + 1,
    correct          = p.correct + case when v_ok then 1 else 0 end,
    last_correct     = v_ok,
    box              = v_box,
    due_at           = now() + make_interval(days => v_days[v_box + 1]),
    last_answered_at = now();

  if p_session_id is not null then
    select mode into v_mode from public.sessions where id = p_session_id and user_id = auth.uid();
    if not found then raise exception 'Session not found'; end if;

    if v_mode = 'mock' then
      if v_type = 'CM' then
        -- partial marks, never below 0 for a question
        v_mark := greatest(0, ((select count(*) from unnest(v_sel) s where s = any(v_key))
                 - (select count(*) from unnest(v_sel) s where not (s = any(v_key))))::numeric
                 / greatest(cardinality(v_key), 1));
      else
        v_mark := case when v_ok then 1 else 0 end;
      end if;
    end if;

    insert into public.answers (user_id, session_id, question_id, selected, is_correct, mark)
    values (auth.uid(), p_session_id, p_question_id, v_sel, v_ok, v_mark);
    update public.sessions
       set answered = answered + 1,
           correct  = correct + case when v_ok then 1 else 0 end,
           points   = case when v_mode = 'mock' then coalesce(points, 0) + v_mark else points end
     where id = p_session_id;
  else
    insert into public.answers (user_id, question_id, selected, is_correct)
    values (auth.uid(), p_question_id, v_sel, v_ok);
  end if;

  return v_ok;
end;
$function$;

create or replace function public.my_revision(p_set smallint)
returns json language sql stable security invoker set search_path = public as $$
  -- one row per missed question:
  -- [question id, topic id, CS/CM, answered, wrong, partly right, right,
  --  misses in practice, misses in mocks, last result ('right'|'partial'|'wrong'), last answered]
  with a as (
    select a.question_id, a.answered_at,
           case when a.is_correct then 'right'
                when q.qtype = 'CM' and a.selected && coalesce(q.correct, array[q.correct_index]) then 'partial'
                else 'wrong' end as kind,
           coalesce(s.mode = 'mock', false) as in_mock
      from public.answers a
      join public.questions q on q.id = a.question_id
      left join public.sessions s on s.id = a.session_id
     where a.user_id = (select auth.uid()) and q.active and q.set_id = p_set
  ), g as (
    select a.question_id,
           count(*) as n,
           count(*) filter (where kind = 'wrong') as wrong,
           count(*) filter (where kind = 'partial') as partial,
           count(*) filter (where kind = 'right') as right_,
           count(*) filter (where kind <> 'right' and not in_mock) as miss_practice,
           count(*) filter (where kind <> 'right' and in_mock) as miss_mock,
           (array_agg(kind order by answered_at desc))[1] as last_kind,
           max(answered_at) as last_at
      from a group by a.question_id
     having count(*) filter (where kind <> 'right') > 0
  )
  select coalesce(json_agg(json_build_array(g.question_id, q.category_id, q.qtype, g.n, g.wrong, g.partial, g.right_,
           g.miss_practice, g.miss_mock, g.last_kind, g.last_at) order by g.wrong + g.partial desc, g.question_id), '[]'::json)
    from g join public.questions q on q.id = g.question_id;
$$;
revoke all on function public.my_revision(smallint) from public, anon;
grant execute on function public.my_revision(smallint) to authenticated;
