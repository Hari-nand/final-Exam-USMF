-- Migration 025: "Most missed by the group" can rank up to 200 questions (was 50), so the app can
-- skip the ones a learner has already answered right and move on to the next most-missed ones.
create or replace function public.most_missed_ids(p_limit integer default 20, p_set smallint default null::smallint)
 returns setof bigint
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with first_try as (
    select distinct on (a.user_id, a.question_id) a.question_id, a.is_correct
    from public.answers a order by a.user_id, a.question_id, a.answered_at
  )
  select f.question_id from first_try f
  join public.questions q on q.id = f.question_id and q.active
   and q.set_id = any (private.my_sets()) and (p_set is null or q.set_id = p_set)
  where private.is_active()
  group by f.question_id having count(*) >= 3 and count(*) filter (where not f.is_correct) > 0
  order by count(*) filter (where not f.is_correct)::numeric / count(*) desc, count(*) desc, f.question_id
  limit least(greatest(p_limit, 1), 200);
$function$;
