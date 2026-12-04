-- 027: Correct answers review.
-- my_correct(p_set): for the signed-in learner, every question in the set they have answered
-- fully right at least once, in practice or in mock exams, with counts.
-- SECURITY INVOKER: row rules limit it to the learner's own answers.

create or replace function public.my_correct(p_set smallint)
returns json language sql stable security invoker set search_path = public as $$
  -- one row per question answered right at least once:
  -- [question id, topic id, CS/CM, answered, right, right in practice, right in mocks,
  --  times missed (wrong or partly right), last result ('right'|'partial'|'wrong'), last answered]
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
           count(*) filter (where kind = 'right') as right_,
           count(*) filter (where kind = 'right' and not in_mock) as right_practice,
           count(*) filter (where kind = 'right' and in_mock) as right_mock,
           count(*) filter (where kind <> 'right') as missed,
           (array_agg(kind order by answered_at desc))[1] as last_kind,
           max(answered_at) as last_at
      from a group by a.question_id
     having count(*) filter (where kind = 'right') > 0
  )
  select coalesce(json_agg(json_build_array(g.question_id, q.category_id, q.qtype, g.n, g.right_,
           g.right_practice, g.right_mock, g.missed, g.last_kind, g.last_at) order by q.category_id, g.question_id), '[]'::json)
    from g join public.questions q on q.id = g.question_id;
$$;
revoke all on function public.my_correct(smallint) from public, anon;
grant execute on function public.my_correct(smallint) to authenticated;
