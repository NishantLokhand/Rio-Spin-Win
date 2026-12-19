-- Restore the previous dashboard display scope. No inventory rows are changed.
begin;
set local lock_timeout = '3s';
set local statement_timeout = '15s';

do $rollback$
declare
  v_def text;
  v_join text := ' join public.app_users inventory_user on inventory_user.id=i.promoter_id'
    || ' and inventory_user.is_active'
    || ' and not (inventory_user.id=any((select public._report_excluded_user_ids())::uuid[]))'
    || ' and inventory_user.full_name !~* ''(^|[^[:alnum:]])(demo|test)([^[:alpha:]]|$)'''
    || ' and inventory_user.login_id !~* ''^(demo|test)([^[:alpha:]]|$)''';
  v_scope text := ',''stock_scope'',''active_non_test''';
begin
  select pg_get_functiondef('public.dashboard_kpis(jsonb)'::regprocedure) into v_def;
  if position(v_join in v_def)=0 and position(v_scope in v_def)=0 then return; end if;
  if (length(v_def)-length(replace(v_def,v_join,'')))<>length(v_join)
     or (length(v_def)-length(replace(v_def,v_scope,'')))<>length(v_scope) then
    raise exception 'Unexpected dashboard definition; rollback aborted';
  end if;
  v_def := replace(replace(v_def,v_join,''),v_scope,'');
  execute v_def;
end $rollback$;

notify pgrst,'reload schema';
commit;
