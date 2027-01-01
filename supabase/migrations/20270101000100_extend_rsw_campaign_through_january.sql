-- Extend the existing campaign through January 2027. Preserve allocation and history.
begin;
set local lock_timeout='5s';
do $extend$
declare c public.campaigns;
begin
  select * into strict c from public.campaigns where code='RSW-2026' for update;
  if c.status <> 'active' or c.end_date is null or c.end_date < date '2026-12-31' then
    raise exception 'Unexpected campaign state; review before extending';
  end if;
  if c.end_date < date '2027-01-31' then
    update public.campaigns set end_date=date '2027-01-31',updated_at=now() where id=c.id;
  end if;
end $extend$;
commit;
