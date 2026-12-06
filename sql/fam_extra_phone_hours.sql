begin;

create table if not exists public.fam_extra_phone_hours (
  id uuid primary key default gen_random_uuid(),
  child_id uuid not null references public.fam_users(id),
  day_date date not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'denied')),
  requested_by uuid not null references public.fam_users(id),
  approved_by uuid references public.fam_users(id),
  approved_at timestamptz,
  denied_by uuid references public.fam_users(id),
  created_at timestamptz not null default now()
);

create unique index if not exists fam_extra_phone_hours_pending_idx
  on public.fam_extra_phone_hours (child_id, day_date) where status = 'pending';
create index if not exists fam_extra_phone_hours_approved_idx
  on public.fam_extra_phone_hours (child_id, day_date) where status = 'approved';

alter table public.fam_extra_phone_hours enable row level security;
drop policy if exists fam_extra_phone_hours_open on public.fam_extra_phone_hours;
create policy fam_extra_phone_hours_open on public.fam_extra_phone_hours
  for all using (true) with check (true);
grant all on table public.fam_extra_phone_hours to anon, authenticated, public;

create or replace function public.fam_check_extra_phone_hour()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'pending' or new.requested_by is distinct from new.child_id
       or not exists (select 1 from public.fam_users where id = new.child_id and role = 'child') then
      raise exception 'extra_phone_invalid_request';
    end if;
  elsif new.id is distinct from old.id
     or new.child_id is distinct from old.child_id
     or new.day_date is distinct from old.day_date
     or new.requested_by is distinct from old.requested_by
     or old.status <> 'pending' then
    raise exception 'extra_phone_invalid_transition';
  end if;

  if new.status = 'approved' then
    if new.denied_by is not null or not exists (
      select 1 from public.fam_users
      where id = new.approved_by and role in ('dad', 'mom', 'gran')
    ) then
      raise exception 'extra_phone_parent_required';
    end if;
    new.approved_at := now();
  elsif new.status = 'denied' then
    if new.approved_by is not null or not exists (
      select 1 from public.fam_users
      where id = new.denied_by and role in ('dad', 'mom', 'gran')
    ) then
      raise exception 'extra_phone_parent_required';
    end if;
    new.approved_at := null;
  elsif new.approved_by is not null or new.denied_by is not null or new.approved_at is not null then
    raise exception 'extra_phone_invalid_transition';
  end if;
  return new;
end;
$$;

drop trigger if exists fam_check_extra_phone_hour on public.fam_extra_phone_hours;
create trigger fam_check_extra_phone_hour
  before insert or update on public.fam_extra_phone_hours
  for each row execute function public.fam_check_extra_phone_hour();

create or replace function public.fam_check_weekend_ticket()
returns trigger language plpgsql set search_path = '' as $$
declare
  item_minutes integer;
  child_settings jsonb;
  purchased timestamptz := coalesce(new.purchased_at, now());
  ny_date date := (purchased at time zone 'America/New_York')::date;
  used_minutes bigint;
  extra_minutes bigint;
begin
  if new.paid_gold is true then
    return new;
  end if;

  select coalesce(timer_minutes, 60) into item_minutes
    from public.fam_store_items where id = new.item_id and weekend_only;
  if not found then
    return new;
  end if;

  select settings into child_settings from public.fam_users where id = new.child_id;
  if (child_settings->>'weekday_ok') is distinct from 'true'
     and not public.fam_is_shop_weekend(purchased) then
    raise exception 'no_school_or_weekend_required';
  end if;

  -- Serialize purchases for this child and date before reading the daily total.
  perform pg_advisory_xact_lock(hashtext(new.child_id::text), ny_date - date '2000-01-01');
  select coalesce(sum(coalesce(i.timer_minutes, 60)), 0) into used_minutes
    from public.fam_tickets t join public.fam_store_items i on i.id = t.item_id
    where t.child_id = new.child_id and i.weekend_only and t.paid_gold is not true
      and t.purchased_at >= (ny_date::timestamp at time zone 'America/New_York')
      and t.purchased_at < ((ny_date + 1)::timestamp at time zone 'America/New_York');

  select 60 * count(*) into extra_minutes
    from public.fam_extra_phone_hours
    where child_id = new.child_id and day_date = ny_date and status = 'approved';

  if used_minutes + item_minutes > coalesce((child_settings->>'daily_cap_min')::integer, 120) + extra_minutes then
    raise exception 'weekend_cap_exceeded';
  end if;
  new.purchased_at := purchased;
  return new;
end;
$$;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime' and not puballtables)
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'fam_extra_phone_hours'
     ) then
    alter publication supabase_realtime add table public.fam_extra_phone_hours;
  end if;
end;
$$;

commit;
