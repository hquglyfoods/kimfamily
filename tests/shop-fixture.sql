set client_min_messages = warning;
set timezone = 'UTC';

create role anon;
create role authenticated;
create table fam_users (id uuid primary key, role text, settings jsonb);
create table fam_store_items (id int primary key, weekend_only boolean, timer_minutes int);
create table fam_tickets (
  child_id uuid references fam_users, item_id int references fam_store_items,
  paid_gold boolean, purchased_at timestamptz default now()
);
create publication supabase_realtime;
\ir ../sql/fam_no_school_days.sql

create function pg_temp.check_case(label text, query text, expected_error text default null)
returns text language plpgsql as $$
declare
  result boolean;
  is_assertion boolean := query like 'select %';
  actual_error text;
begin
  begin
    if is_assertion then
      execute query into result;
    else
      execute query;
    end if;
  exception when others then
    actual_error := sqlerrm;
  end;
  if expected_error is distinct from actual_error or (is_assertion and result is not true and actual_error is null) then
    raise exception 'FAIL % (expected error %, got %, result %)', label, expected_error, actual_error, result;
  end if;
  return 'PASS ' || label;
end;
$$;

insert into fam_users values
  ('00000000-0000-0000-0000-000000000001','child',null),
  ('00000000-0000-0000-0000-000000000002','child',null),
  ('00000000-0000-0000-0000-000000000003','child','{"weekday_ok":true,"daily_cap_min":60}'),
  ('00000000-0000-0000-0000-000000000004','mom',null);
insert into fam_store_items values (1,true,null), (2,false,null);
