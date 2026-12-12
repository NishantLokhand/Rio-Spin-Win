-- The hosted database enforces safe updates. The three candidate-set updates
-- intentionally touch the full temporary candidate table, so give each an
-- explicit predicate while leaving persistent data filters unchanged.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

do $fix$
declare
  v_def text;
  v_fixed text;
  v_total integer;
  v_patched integer := 0;
  r record;
begin
  select pg_get_functiondef(
    'public._draw_prize_version10(public.campaigns,public.prize_configs,uuid,text)'::regprocedure
  ) into strict v_def;

  select count(*) into v_total
    from regexp_matches(v_def, '(update _v10_candidates(?: c)? set [^;]+;)', 'g');
  if v_total <> 3 then
    raise exception 'Expected the three V10 candidate updates; found %. No function changes committed.',v_total;
  end if;

  v_fixed := v_def;
  for r in
    select m[1] as stmt
      from regexp_matches(v_def, '(update _v10_candidates(?: c)? set [^;]+;)', 'g') m
  loop
    if position(' where ' in lower(r.stmt)) = 0 then
      v_fixed := replace(v_fixed,r.stmt,left(r.stmt,length(r.stmt)-1)||' where true;');
      v_patched := v_patched+1;
    end if;
  end loop;

  if v_patched = 0 then
    if (select count(*) from regexp_matches(v_fixed, 'update _v10_candidates(?: c)? set [^;]+ where true;', 'g')) = 3 then
      return;
    end if;
    raise exception 'V10 candidate updates are in an unexpected state; no function changes committed.';
  elsif v_patched <> 3 then
    raise exception 'Expected to patch all three V10 candidate updates; patched %. No function changes committed.',v_patched;
  end if;

  execute v_fixed;
end
$fix$;

notify pgrst,'reload schema';
commit;
