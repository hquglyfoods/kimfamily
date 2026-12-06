\ir shop-fixture.sql
create temp table original_guard as select prosrc from pg_proc where oid='public.fam_check_weekend_ticket()'::regprocedure;
\ir ../sql/fam_extra_phone_hours.sql
\ir ../sql/fam_extra_phone_hours.sql

create temp view test_profiles as
  select '00000000-0000-0000-0000-000000000001'::uuid as kid,
         '00000000-0000-0000-0000-000000000002'::uuid as sibling,
         '00000000-0000-0000-0000-000000000003'::uuid as custom_kid,
         '00000000-0000-0000-0000-000000000004'::uuid as mom,
         '00000000-0000-0000-0000-000000000005'::uuid as dad,
         '00000000-0000-0000-0000-000000000006'::uuid as gran;

insert into fam_users select dad,'dad',null from test_profiles;
insert into fam_users select gran,'gran',null from test_profiles;

create function pg_temp.buy(buyer uuid, at_time timestamptz, gold boolean default false)
returns boolean language plpgsql as $$
begin
  insert into fam_tickets values (buyer,1,gold,at_time);
  return true;
end;
$$;

create function pg_temp.request(buyer uuid, on_day date)
returns uuid language sql as $$
  insert into fam_extra_phone_hours(child_id,day_date,requested_by)
  values (buyer,on_day,buyer) returning id;
$$;

select pg_temp.check_case('migration reruns with one trigger, policy and Realtime membership', $$select
  (select count(*)=1 from pg_publication_tables where pubname='supabase_realtime' and tablename='fam_extra_phone_hours')
  and (select count(*)=1 from pg_trigger where tgname='fam_check_extra_phone_hour')
  and (select count(*)=1 from pg_policies where tablename='fam_extra_phone_hours')$$);
select pg_temp.check_case('two tickets fill the default cap across UTC midnight on Saturday NY', $$select
  pg_temp.buy(kid,'2026-12-05 23:00Z') and pg_temp.buy(kid,'2026-12-06 00:00Z') from test_profiles$$);
select pg_temp.check_case('base cap blocks purchase', $$select pg_temp.buy(kid,'2026-12-06 01:00Z') from test_profiles$$,
  'weekend_cap_exceeded');
select pg_temp.check_case('one pending request per child and NY day', $$select
  pg_temp.request(kid,'2026-12-05') is not null from test_profiles$$);
select pg_temp.check_case('duplicate pending fails', $$select pg_temp.request(kid,'2026-12-05') is not null from test_profiles$$,
  'duplicate key value violates unique constraint "fam_extra_phone_hours_pending_idx"');
select pg_temp.check_case('sibling and next day have separate pending keys', $$select
  pg_temp.request(sibling,'2026-12-05') is not null and pg_temp.request(kid,'2026-12-06') is not null from test_profiles$$);
select pg_temp.check_case('pending request adds no time', $$select pg_temp.buy(kid,'2026-12-06 01:00Z') from test_profiles$$,
  'weekend_cap_exceeded');
select pg_temp.check_case('child cannot approve', $$update fam_extra_phone_hours set status='approved', approved_by=child_id$$,
  'extra_phone_parent_required');
select pg_temp.check_case('child cannot deny', $$update fam_extra_phone_hours set status='denied', denied_by=child_id$$,
  'extra_phone_parent_required');
select pg_temp.check_case('gran cannot approve extra phone hours', $$update fam_extra_phone_hours
  set status='approved', approved_by=(select gran from test_profiles) where status='pending'$$,
  'extra_phone_parent_required');
select pg_temp.check_case('gran cannot deny extra phone hours', $$update fam_extra_phone_hours
  set status='denied', denied_by=(select gran from test_profiles) where status='pending'$$,
  'extra_phone_parent_required');
select pg_temp.check_case('request date and child are immutable', $$update fam_extra_phone_hours set day_date='2026-12-08'$$,
  'extra_phone_invalid_transition');
select pg_temp.check_case('request child cannot be changed', $$update fam_extra_phone_hours
  set child_id=(select custom_kid from test_profiles)$$,'extra_phone_invalid_transition');
update fam_extra_phone_hours set status='denied',denied_by=mom from test_profiles
where child_id=kid and day_date='2026-12-05';
select pg_temp.check_case('denial frees the pending key', $$select pg_temp.request(kid,'2026-12-05') is not null from test_profiles$$);

create temp table competing_request as select id from fam_extra_phone_hours,test_profiles
  where child_id=kid and day_date='2026-12-05' and status='pending';
with first_parent as (
  update fam_extra_phone_hours set status='approved',approved_by=mom
  from test_profiles where id=(select id from competing_request) and status='pending'
  returning approved_at
)
select case when count(approved_at)=1 then 'PASS first parent approves exactly once'
  else pg_temp.check_case('first parent approves exactly once','select false') end as check_case
from first_parent;

-- The second parent uses the same stale request ID and the same status predicate.
with second_parent as (
  update fam_extra_phone_hours set status='approved',approved_by=dad
  from test_profiles where id=(select id from competing_request) and status='pending' returning 1
)
select case when count(*)=0 then 'PASS second parent update touches zero rows'
  else pg_temp.check_case('second parent update touches zero rows','select false') end as check_case
from second_parent;

select pg_temp.check_case('exactly one approved row retains first decision and timestamp', $$select
  count(*)=1 and bool_and(approved_by=mom and approved_at is not null)
  from fam_extra_phone_hours,test_profiles where child_id=kid and day_date='2026-12-05' and status='approved'$$);
select pg_temp.check_case('unguarded retry cannot overwrite the approved row', $$update fam_extra_phone_hours
  set approved_by=(select dad from test_profiles) where id=(select id from competing_request)$$,'extra_phone_invalid_transition');
select pg_temp.check_case('approved row cannot return to pending', $$update fam_extra_phone_hours
  set status='pending' where id=(select id from competing_request)$$,'extra_phone_invalid_transition');
select pg_temp.check_case('one approval buys exactly one more ticket', $$select pg_temp.buy(kid,'2026-12-06 01:00Z') from test_profiles$$);
select pg_temp.check_case('double approval did not add a second hour', $$select pg_temp.buy(kid,'2026-12-06 02:00Z') from test_profiles$$,
  'weekend_cap_exceeded');
select pg_temp.check_case('same child can request again after approval', $$select pg_temp.request(kid,'2026-12-05') is not null from test_profiles$$);
update fam_extra_phone_hours set status='approved',approved_by=dad from test_profiles
where child_id=kid and day_date='2026-12-05' and status='pending';
select pg_temp.check_case('second approval allows fourth ticket one second before EST midnight', $$select
  pg_temp.buy(kid,'2026-12-06 04:59:59Z') from test_profiles$$);
select pg_temp.check_case('fifth ticket exceeds stacked 240 minute cap', $$select pg_temp.buy(kid,'2026-12-06 04:59:59Z') from test_profiles$$,
  'weekend_cap_exceeded');
select pg_temp.check_case('gold still bypasses stacked cap', $$select pg_temp.buy(kid,'2026-12-06 04:59:59Z',true) from test_profiles$$);
select pg_temp.check_case('from EST midnight new purchases get base cap only', $$select
  pg_temp.buy(kid,'2026-12-06 05:00:00Z') and pg_temp.buy(kid,'2026-12-06 06:00Z') from test_profiles$$);
select pg_temp.check_case('old approval does not raise new NY date cap', $$select pg_temp.buy(kid,'2026-12-06 07:00Z') from test_profiles$$,
  'weekend_cap_exceeded');
select pg_temp.check_case('old approval does not raise sibling cap', $$select
  pg_temp.buy(sibling,'2026-12-06 01:00Z') and pg_temp.buy(sibling,'2026-12-06 02:00Z') from test_profiles$$);
select pg_temp.check_case('sibling third ticket rejected', $$select pg_temp.buy(sibling,'2026-12-06 03:00Z') from test_profiles$$,
  'weekend_cap_exceeded');

select pg_temp.request(custom_kid,'2026-07-11') from test_profiles;
update fam_extra_phone_hours set status='approved',approved_by=mom from test_profiles where child_id=custom_kid;
select pg_temp.check_case('custom 60 minute cap becomes 120 on approved EDT date', $$select
  pg_temp.buy(custom_kid,'2026-07-11 23:00Z') and pg_temp.buy(custom_kid,'2026-07-12 03:59:59Z') from test_profiles$$);
select pg_temp.check_case('at EDT midnight next day gets only custom cap', $$select pg_temp.buy(custom_kid,'2026-07-12 04:00Z') from test_profiles$$);
select pg_temp.check_case('EDT second ticket next day still exceeds custom cap', $$select pg_temp.buy(custom_kid,'2026-07-12 05:00Z') from test_profiles$$,
  'weekend_cap_exceeded');

insert into fam_no_school_days(day_date,status,requested_by)
select '2026-12-07','pending',kid from test_profiles;
update fam_no_school_days set status='approved',approved_by=gran from test_profiles
where day_date='2026-12-07';
select pg_temp.check_case('gran can still approve No School Day', $$select exists (
  select 1 from fam_no_school_days,test_profiles
  where day_date='2026-12-07' and status='approved' and approved_by=gran)$$);
select pg_temp.check_case('approved No School Day still allows purchase', $$select pg_temp.buy(kid,'2026-12-07 19:00Z') from test_profiles$$);
select pg_temp.request(kid,'2026-12-08') from test_profiles;
update fam_extra_phone_hours set status='approved',approved_by=dad from test_profiles
where child_id=kid and day_date='2026-12-08';
select pg_temp.check_case('ordinary weekday still blocks even with extra approval', $$select pg_temp.buy(kid,'2026-12-08 19:00Z') from test_profiles$$,
  'no_school_or_weekend_required');

\ir ../sql/fam_extra_phone_hours_ROLLBACK.sql
\ir ../sql/fam_extra_phone_hours_ROLLBACK.sql
select pg_temp.check_case('rollback removes extra objects, preserves No School Day, and restores byte-identical guard', $$select
  to_regclass('public.fam_extra_phone_hours') is null
  and to_regclass('public.fam_extra_phone_hours_pending_idx') is null
  and to_regclass('public.fam_extra_phone_hours_approved_idx') is null
  and to_regprocedure('public.fam_check_extra_phone_hour()') is null
  and not exists(select 1 from pg_trigger where tgname='fam_check_extra_phone_hour')
  and not exists(select 1 from pg_policies where tablename='fam_extra_phone_hours')
  and not exists(select 1 from pg_publication_tables where tablename='fam_extra_phone_hours')
  and exists(select 1 from pg_publication_tables where tablename='fam_no_school_days')
  and fam_is_shop_weekend('2026-12-07 19:00Z')
  and (select prosrc from pg_proc where oid='public.fam_check_weekend_ticket()'::regprocedure) =
    (select prosrc from original_guard)$$);
select pg_temp.check_case('restored 120 minute guard rejects further stamp tickets', $$select
  pg_temp.buy(kid,'2026-12-06 01:00Z') from test_profiles$$,'weekend_cap_exceeded');
