-- Restore the RSW-2026 campaign total to ₹5 lakh if it is still ₹25 lakh.
-- Does not change daily budget, state allocations or enforcement.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

do $budget_rollback$
declare
  v_matches integer;
  v_budget numeric;
begin
  select count(*) into v_matches from public.campaigns where code='RSW-2026';
  if v_matches<>1 then
    raise exception 'Expected exactly one RSW-2026 campaign, found %; no changes committed',v_matches;
  end if;
  select total_budget into v_budget from public.campaigns where code='RSW-2026' for update;
  if v_budget=500000 then
    raise notice 'RSW-2026 campaign total is already ₹5 lakh; no changes needed';
  elsif v_budget=2500000 then
    update public.campaigns set total_budget=500000
      where code='RSW-2026' and total_budget=2500000;
    if not found then raise exception 'Campaign budget changed during rollback; transaction rolled back'; end if;
  else
    raise exception 'Expected current total budget ₹25 lakh or rollback target ₹5 lakh, found %; no changes committed',v_budget;
  end if;
end $budget_rollback$;

commit;
