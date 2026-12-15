-- Keep calendar-only history intact. No time or time zone was recorded on those dates.
begin;

alter table public.property_inspections add column if not exists scheduled_at timestamptz;

create or replace function mushavo_private.guard_inspection_appointment()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.revises_inspection_id is not null then
      select original.scheduled_at into new.scheduled_at
        from public.property_inspections original where original.id = new.revises_inspection_id;
    end if;
  elsif old.scheduled_at is not null and new.scheduled_at is not distinct from old.scheduled_at
      and new.scheduled_for is distinct from old.scheduled_for then
    -- A date-only client cannot knowingly reschedule a timed appointment.
    raise exception 'Inspection changed. Refresh before changing the appointment.';
  end if;
  return new;
end;
$$;

revoke all on function mushavo_private.guard_inspection_appointment() from public, anon, authenticated, service_role;
drop trigger if exists property_inspections_appointment_guard on public.property_inspections;
create trigger property_inspections_appointment_guard before insert or update of scheduled_for
  on public.property_inspections for each row execute function mushavo_private.guard_inspection_appointment();

-- Older installations use timestamptz for scheduled_for, while fresh installations
-- use date. Keep date coercions at UTC midnight even when called from another zone.
-- This is function-local. The original signature, grants and records do not change.
alter function public.save_inspection_version(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz)
  set timezone = 'UTC';

-- The extra required argument distinguishes this call from the old PostgREST route.
-- Reuse the versioned save for authorization, tenancy, comparison and stale-write checks.
create or replace function public.save_inspection_version(
  p_inspection_id uuid, p_unit_id uuid, p_inspection_type text, p_status text, p_scheduled_for timestamptz,
  p_inspected_at timestamptz, p_compared_to_inspection_id uuid, p_meter_readings jsonb, p_room_conditions jsonb,
  p_summary_notes text, p_deposit_deduction_amount numeric, p_deposit_deduction_notes text,
  p_expected_updated_at timestamptz, p_scheduled_date date
) returns public.property_inspections language plpgsql security definer
set search_path = '' set timezone = 'UTC' as $$
declare
  saved public.property_inspections;
  prior_date date;
begin
  if p_scheduled_for is not null and (p_scheduled_date is null or not isfinite(p_scheduled_for) or
    p_scheduled_date not between (p_scheduled_for at time zone 'UTC' - interval '12 hours')::date
                             and (p_scheduled_for at time zone 'UTC' + interval '14 hours')::date) then
    raise exception 'Invalid inspection appointment.';
  end if;

  -- Preserve the calendar day until the versioned save has locked and checked the row.
  if p_inspection_id is not null then
    select scheduled_for into prior_date from public.property_inspections where id=p_inspection_id;
  end if;
  saved := public.save_inspection_version(
    p_inspection_id, p_unit_id, p_inspection_type, p_status, prior_date, p_inspected_at,
    p_compared_to_inspection_id, p_meter_readings, p_room_conditions, p_summary_notes,
    p_deposit_deduction_amount, p_deposit_deduction_notes, p_expected_updated_at);

  -- An unchanged instant retains its original calendar day even when edited in another zone.
  if saved.scheduled_at is distinct from p_scheduled_for or
      (p_scheduled_for is null and saved.scheduled_for is distinct from p_scheduled_date) then
    update public.property_inspections set scheduled_for=p_scheduled_date, scheduled_at=p_scheduled_for
      where id=saved.id returning * into saved;
  end if;
  return saved;
end;
$$;

revoke all on function public.save_inspection_version(uuid,uuid,text,text,timestamptz,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz,date)
  from public, anon, authenticated, service_role;
grant execute on function public.save_inspection_version(uuid,uuid,text,text,timestamptz,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz,date)
  to authenticated;
notify pgrst, 'reload schema';

commit;
