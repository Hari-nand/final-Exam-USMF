-- 030: Mock exams can build papers from the learner's mock history only.
-- my_mock_status(p_set): for the signed-in learner, every question in the set that
-- has been answered in a mock exam, with whether the latest mock answer was right.
-- SECURITY INVOKER: row rules limit it to the learner's own answers.
create or replace function public.my_mock_status(p_set smallint)
returns json language sql stable security invoker set search_path = public as $$
  -- one row per question: [question id, 1 if the latest mock answer was right else 0]
  select coalesce(json_agg(json_build_array(question_id, case when last_ok then 1 else 0 end)), '[]'::json)
    from (
      select distinct on (a.question_id) a.question_id, a.is_correct as last_ok
        from public.answers a
        join public.sessions s on s.id = a.session_id and s.mode = 'mock'
        join public.questions q on q.id = a.question_id
       where a.user_id = (select auth.uid()) and q.active and q.set_id = p_set
       order by a.question_id, a.answered_at desc, a.id desc
    ) x;
$$;
revoke all on function public.my_mock_status(smallint) from public, anon;
grant execute on function public.my_mock_status(smallint) to authenticated;
