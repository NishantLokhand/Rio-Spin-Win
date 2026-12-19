-- Dashboard inventory shows balances held by active, non-test accounts.
-- Stock, movements, reservations and draw rules remain unchanged.
begin;
set local lock_timeout = '3s';
set local statement_timeout = '15s';

do $patch$
declare
  v_def text;
  v_stock_anchor text := 'select i.prize_id, sum(i.on_hand) on_hand, sum(i.reserved) reserved from public.promoter_inventory i';
  v_scope_anchor text := '''stock'',v_stock';
begin
  if to_regprocedure('public.dashboard_kpis(jsonb)') is null
     or to_regprocedure('public._report_excluded_user_ids()') is null then
    raise exception 'Required dashboard or exclusion function is missing';
  end if;
  select pg_get_functiondef('public.dashboard_kpis(jsonb)'::regprocedure) into v_def;
  if position('''stock_scope'',''active_non_test''' in v_def)>0 then return; end if;
  if (length(v_def)-length(replace(v_def,v_stock_anchor,'')))<>length(v_stock_anchor)
     or (length(v_def)-length(replace(v_def,v_scope_anchor,'')))<>length(v_scope_anchor) then
    raise exception 'Unexpected dashboard definition; no changes committed';
  end if;
  v_def := replace(v_def,v_stock_anchor,
    v_stock_anchor || ' join public.app_users inventory_user on inventory_user.id=i.promoter_id'
    || ' and inventory_user.is_active'
    || ' and not (inventory_user.id=any((select public._report_excluded_user_ids())::uuid[]))'
    || ' and inventory_user.full_name !~* ''(^|[^[:alnum:]])(demo|test)([^[:alpha:]]|$)'''
    || ' and inventory_user.login_id !~* ''^(demo|test)([^[:alpha:]]|$)''');
  v_def := replace(v_def,v_scope_anchor,v_scope_anchor||',''stock_scope'',''active_non_test''');
  execute v_def;
end $patch$;

notify pgrst,'reload schema';
commit;
