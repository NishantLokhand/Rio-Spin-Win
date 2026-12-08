-- Raise the RIO SPIN & WIN 2026 campaign total from ₹5 lakh to ₹25 lakh.
-- Preserve the existing daily budget, state allocations and enforcement flag.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

do $budget_update$
declare
  v_matches integer;
  v_budget numeric;
begin
  select count(*) into v_matches from public.campaigns where code='RSW-2026';
  if v_matches<>1 then
    raise exception 'Expected exactly one RSW-2026 campaign, found %; no changes committed',v_matches;
  end if;
  select total_budget into v_budget from public.campaigns where code='RSW-2026' for update;
  if v_budget=2500000 then
    raise notice 'RSW-2026 campaign total is already ₹25 lakh; no changes needed';
  elsif v_budget=500000 then
    update public.campaigns set total_budget=2500000
      where code='RSW-2026' and total_budget=500000;
    if not found then raise exception 'Campaign budget changed during update; transaction rolled back'; end if;
  else
    raise exception 'Expected current total budget ₹5 lakh or target ₹25 lakh, found %; no changes committed',v_budget;
  end if;
end $budget_update$;

commit;
