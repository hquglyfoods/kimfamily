begin;

create or replace function public.fam_check_weekend_ticket()
returns trigger language plpgsql set search_path = '' as $$
declare
  item_minutes integer;
  child_settings jsonb;
  purchased timestamptz := coalesce(new.purchased_at, now());
  ny_date date := (purchased at time zone 'America/New_York')::date;
  used_minutes bigint;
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

  if used_minutes + item_minutes > coalesce((child_settings->>'daily_cap_min')::integer, 120) then
    raise exception 'weekend_cap_exceeded';
  end if;
  new.purchased_at := purchased;
  return new;
end;
$$;

-- Dropping the table removes its trigger, policy, index and publication membership.
drop table if exists public.fam_extra_phone_hours;
drop function if exists public.fam_check_extra_phone_hour();

commit;
