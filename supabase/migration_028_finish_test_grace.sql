-- 028: Let a device finish the test it already started for 15 minutes after the
-- one-device rule (or the idle rule) signs it out.
--
-- Why: in exam mode the app saves all answers when the learner presses Submit.
-- If the learner signed in on another device a moment before, every save was
-- refused ("Account is not active") and the answers were lost.
--
-- What is allowed in the grace window: saving answers to a test that belongs to
-- this learner, is not finished yet, and was started on that device before it
-- was signed out. Everything else (starting a new test, marks, drafts, answers
-- outside a test) stays blocked at once. Admin sign-outs, normal sign-outs,
-- expired sessions and the country rule get no grace.

create or replace function private.can_finish_test(p_session_id bigint)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare
  c public.security_settings%rowtype;
  s public.user_sessions%rowtype;
  v_state text;
  v_ended timestamptz;
  v_started timestamptz;
begin
  if p_session_id is null or auth.uid() is null then return false; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and active) then return false; end if;
  if private.geo_block() is not null then return false; end if;

  select * into s from public.user_sessions where session_id = private.jwt_session() and user_id = auth.uid();
  if not found then return false; end if;

  v_state := private.session_state(s.session_id, auth.uid());
  if v_state not in ('replaced', 'idle') then return false; end if;

  select * into c from public.security_settings where id;
  v_ended := coalesce(s.ended_at, s.last_seen + make_interval(mins => c.idle_minutes + 2));
  if v_ended < now() - interval '15 minutes' then return false; end if;

  select started_at into v_started from public.sessions
   where id = p_session_id and user_id = auth.uid() and finished_at is null;
  if not found then return false; end if;
  return v_started <= v_ended;
end $$;
revoke all on function private.can_finish_test(bigint) from public, anon, authenticated;

-- record_answer: same as before, except the active check also accepts the grace case.
create or replace function public.record_answer(p_question_id bigint, p_selected integer[], p_session_id bigint default null::bigint)
returns boolean language plpgsql security definer set search_path to 'public' as $function$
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
  if not private.is_active() and not private.can_finish_test(p_session_id) then raise exception 'Account is not active'; end if;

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
