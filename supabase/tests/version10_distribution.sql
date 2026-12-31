-- Run against a disposable local database after applying the current schema
-- and Version 10 migration. All inserted users, inventory, and allocation
-- rows are rolled back at the end.
begin;
select plan(1);

alter table public.spins add column if not exists distribution_version smallint;
alter table public.spins add column if not exists distribution_mode text;
alter table public.spins add column if not exists shade_eligible_at_draw boolean;

insert into auth.users(id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
  ('99000000-0000-0000-0000-000000000001','authenticated','authenticated','v10-all-five@local.invalid','',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('99000000-0000-0000-0000-000000000002','authenticated','authenticated','v10-snacks@local.invalid','',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('99000000-0000-0000-0000-000000000003','authenticated','authenticated','v10-dare-speaker@local.invalid','',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('99000000-0000-0000-0000-000000000004','authenticated','authenticated','v10-speaker-only@local.invalid','',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('99000000-0000-0000-0000-000000000005','authenticated','authenticated','v10-admin@local.invalid','',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

insert into public.app_users(id,role,login_id,full_name)
values
  ('99000000-0000-0000-0000-000000000001','promoter','v10-all-five','V10 All Five'),
  ('99000000-0000-0000-0000-000000000002','promoter','v10-snacks','V10 Snacks Only'),
  ('99000000-0000-0000-0000-000000000003','promoter','v10-dare-speaker','V10 Dare Speaker'),
  ('99000000-0000-0000-0000-000000000004','promoter','v10-speaker-only','V10 Speaker Only'),
  ('99000000-0000-0000-0000-000000000005','admin','v10-admin','V10 Local Admin');

insert into public.promoters(user_id,promoter_code,home_state_id)
select u.id,'TEST-'||u.login_id,(select id from public.states where code='UP')
from public.app_users u where u.login_id like 'v10-%';

insert into public.promoter_inventory(promoter_id,prize_id,on_hand,reserved)
select u.id,p.id,5000,0
from public.app_users u cross join public.prizes p
where u.login_id='v10-all-five' and p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER');
insert into public.promoter_inventory(promoter_id,prize_id,on_hand,reserved)
select u.id,p.id,5000,0
from public.app_users u cross join public.prizes p
where u.login_id='v10-snacks' and p.code in ('SNACK5','SNACK10');
insert into public.promoter_inventory(promoter_id,prize_id,on_hand,reserved)
select u.id,p.id,5000,0
from public.app_users u cross join public.prizes p
where u.login_id='v10-dare-speaker' and p.code in ('RIODARE','SPEAKER');
insert into public.promoter_inventory(promoter_id,prize_id,on_hand,reserved)
select u.id,p.id,5000,0
from public.app_users u cross join public.prizes p
where u.login_id='v10-speaker-only' and p.code='SPEAKER';

create temporary table _v10_test_results(case_name text, prize_code text, cost numeric) on commit drop;
do $fixture$
begin
  if to_regclass('public.report_sales_resolved') is null then
    execute 'create view public.report_sales_resolved as select * from public.sales';
  end if;
end $fixture$;

do $test$
declare
  c public.campaigns; cfg public.prize_configs; draw record; code text; i integer;
  avg_all numeric; avg_snacks numeric; avg_ds numeric; avg_temp numeric; temp_dare integer; temp_shades integer;
  expected_all numeric; expected_snacks numeric; expected_ds numeric;
  standard_n integer; temp_n integer; v105_n integer;
begin
  select c0.* into strict c from public.campaigns c0 where c0.code='RSW-2026';
  select * into strict cfg from public.prize_configs where campaign_id=c.id and state_id is null and is_active;
  perform set_config('request.jwt.claim.sub','99000000-0000-0000-0000-000000000005',true);
  perform public.set_prize_v10_distribution_mode(c.id,'v10');
  if public.get_prize_v10_status(c.id)->'all_five_mix' <> '{"SNACK5":5,"SNACK10":5,"SHADES":30,"RIODARE":30,"SPEAKER":30}'::jsonb then
    raise exception 'Standard V10 status does not match the requested mix';
  end if;
  select sum(coalesce(i.unit_cost,p.default_cost)*case p.code when 'SNACK5' then .05 when 'SNACK10' then .05 else .30 end),
    avg(coalesce(i.unit_cost,p.default_cost)) filter(where p.code in ('SNACK5','SNACK10')),
    avg(coalesce(i.unit_cost,p.default_cost)) filter(where p.code in ('RIODARE','SPEAKER'))
    into expected_all,expected_snacks,expected_ds from public.prizes p
    left join public.prize_config_items i on i.prize_id=p.id and i.config_id=cfg.id
    where p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER');

  for i in 1..2000 loop
    select * into strict draw from public._draw_cumulative_prize(c,cfg,'99000000-0000-0000-0000-000000000001','test-all-'||i);
    if i=1 and current_setting('rio.distribution_version',true)<>'10' then raise exception 'Campaign dispatcher did not select Version 10'; end if;
    select p.code into strict code from public.prizes p where p.id=draw.prize_id;
    insert into _v10_test_results values('all-five',code,draw.unit_cost);
  end loop;
  select avg(cost) into avg_all from _v10_test_results where case_name='all-five';
  if abs(avg_all-expected_all)>3 then raise exception 'All-five average cost out of range: %',avg_all; end if;
  if exists(select 1 from (values ('SNACK5',100),('SNACK10',100),('SHADES',600),('RIODARE',600),('SPEAKER',600)) e(code,n)
    left join _v10_test_results r on r.case_name='all-five' and r.prize_code=e.code
    group by e.code,e.n having abs(count(r.prize_code)-e.n)>80) then
    raise exception 'Standard V10 draws outside 5/5/30/30/30 bounds';
  end if;
  if (select count(*) from _v10_test_results where case_name='all-five' and prize_code='RIODARE')=0 then
    raise exception 'All-five stock profile did not award Rio Dare';
  end if;

  for i in 1..1000 loop
    select * into strict draw from public._draw_cumulative_prize(c,cfg,'99000000-0000-0000-0000-000000000002','test-snacks-'||i);
    select p.code into strict code from public.prizes p where p.id=draw.prize_id;
    if code not in ('SNACK5','SNACK10') then raise exception 'Out-of-stock prize awarded in snack-only case: %',code; end if;
    insert into _v10_test_results values('snacks-only',code,draw.unit_cost);
  end loop;
  select avg(cost) into avg_snacks from _v10_test_results where case_name='snacks-only';
  if abs(avg_snacks-expected_snacks)>0.2 then raise exception 'Snack-only mix cost out of range: %',avg_snacks; end if;

  for i in 1..1000 loop
    select * into strict draw from public._draw_cumulative_prize(c,cfg,'99000000-0000-0000-0000-000000000003','test-ds-'||i);
    select p.code into strict code from public.prizes p where p.id=draw.prize_id;
    if code not in ('RIODARE','SPEAKER') then raise exception 'Out-of-stock prize awarded in Dare/Speaker case: %',code; end if;
    insert into _v10_test_results values('dare-speaker',code,draw.unit_cost);
  end loop;
  select avg(cost) into avg_ds from _v10_test_results where case_name='dare-speaker';
  if abs(avg_ds-expected_ds)>3 then raise exception 'Dare/Speaker target mix cost out of range: %',avg_ds; end if;

  for i in 1..10 loop
    select * into strict draw from public._draw_cumulative_prize(c,cfg,'99000000-0000-0000-0000-000000000004','test-speaker-'||i);
    if draw.prize_id<>(select p.id from public.prizes p where p.code='SPEAKER') then raise exception 'Single-stock case awarded the wrong prize'; end if;
  end loop;
  if public._stock_problem(c,cfg,'99000000-0000-0000-0000-000000000002','test') is not null then
    raise exception 'Stock-ready promoter was blocked by stock problem check';
  end if;
  update public.promoter_inventory set on_hand=0,reserved=0
    where promoter_id='99000000-0000-0000-0000-000000000004';
  if public._stock_problem(c,cfg,'99000000-0000-0000-0000-000000000004','test') is null then
    raise exception 'Zero-stock promoter was not blocked from receiving a prize';
  end if;
  begin
    perform * from public._draw_cumulative_prize(c,cfg,'99000000-0000-0000-0000-000000000004','test-empty');
    raise exception 'Zero-stock draw unexpectedly returned a prize';
  exception when others then
    if sqlerrm not like 'OUT_OF_STOCK%' then raise; end if;
  end;
  if not exists(select 1 from public.prize_v10_allocations where promoter_id='99000000-0000-0000-0000-000000000001' and stock_mask=31) then
    raise exception 'All-five inventory mask was not recorded';
  end if;
  perform set_config('request.jwt.claim.sub','99000000-0000-0000-0000-000000000005',true);
  if (public.get_prize_v10_status(c.id)->>'target_avg_cost')::numeric<>78.75 then
    raise exception 'V10 status RPC does not expose the expected average-cost target';
  end if;
  if (public.set_prize_v10_temporary_mix(c.id,true)->>'temporary_mix')::boolean is distinct from true then
    raise exception 'Admin toggle did not activate the temporary mix';
  end if;
  if (public.get_prize_v10_status(c.id)->'all_five_mix'->>'SNACK5')::numeric<>35
     or (public.get_prize_v10_status(c.id)->'all_five_mix'->>'SNACK10')::numeric<>20
     or (public.get_prize_v10_status(c.id)->'all_five_mix'->>'SHADES')::numeric<>20
     or (public.get_prize_v10_status(c.id)->'all_five_mix'->>'RIODARE')::numeric<>20
     or (public.get_prize_v10_status(c.id)->'all_five_mix'->>'SPEAKER')::numeric<>5 then
    raise exception 'Temporary status did not expose 35/20/20/20/5';
  end if;
  for i in 1..1000 loop
    select * into strict draw from public._draw_cumulative_prize(c,cfg,'99000000-0000-0000-0000-000000000001','test-temp-'||i);
    select p.code into strict code from public.prizes p where p.id=draw.prize_id;
    insert into _v10_test_results values('temporary',code,draw.unit_cost);
  end loop;
  select count(*) filter(where prize_code='RIODARE'),count(*) filter(where prize_code='SHADES')
    into temp_dare,temp_shades from _v10_test_results where case_name='temporary';
  select avg(cost) into avg_temp from _v10_test_results where case_name='temporary';
  if abs(temp_dare-200)>60 or abs(temp_shades-200)>60 then
    raise exception 'Temporary mix did not produce 20%% each: Dare %, Shades %',temp_dare,temp_shades;
  end if;
  if abs((select count(*) from _v10_test_results where case_name='temporary' and prize_code='SNACK5')-350)>60
     or abs((select count(*) from _v10_test_results where case_name='temporary' and prize_code='SNACK10')-200)>60
     or abs((select count(*) from _v10_test_results where case_name='temporary' and prize_code='SPEAKER')-50)>35 then
    raise exception 'Temporary mix did not produce 35/20/20/20/5';
  end if;
  if abs(avg_temp-39.488)>3 then raise exception 'Temporary all-stock average cost out of range: %',avg_temp; end if;
  select v10_rebalanced_total_spins,temporary_total_spins into standard_n,temp_n from public.prize_v10_allocations
    where promoter_id='99000000-0000-0000-0000-000000000001' and stock_mask=31;
  if standard_n<>2000 or temp_n<>1000 then raise exception 'Temporary counters were not isolated'; end if;
  perform public.set_prize_v10_distribution_mode(c.id,'v10_5');
  if public.get_prize_v10_status(c.id)->>'active_mode' <> 'v10_5'
     or public.get_prize_v10_status(c.id)->'all_five_mix' <> '{"SHADES":30,"RIODARE":30,"SPEAKER":15,"SNACK10":10,"SNACK5":15}'::jsonb then
    raise exception 'V10.5 status does not match the requested mix';
  end if;
  for i in 1..1000 loop
    select * into strict draw from public._draw_cumulative_prize(c,cfg,'99000000-0000-0000-0000-000000000001','test-v105-'||i);
    if current_setting('rio.distribution_mode',true)<>'v10_5_stock_31' then raise exception 'V10.5 route not selected'; end if;
    select p.code into strict code from public.prizes p where p.id=draw.prize_id;
    insert into _v10_test_results values('v10.5',code,draw.unit_cost);
  end loop;
  if abs((select count(*) from _v10_test_results where case_name='v10.5' and prize_code='SHADES')-300)>60
     or abs((select count(*) from _v10_test_results where case_name='v10.5' and prize_code='RIODARE')-300)>60
     or abs((select count(*) from _v10_test_results where case_name='v10.5' and prize_code='SPEAKER')-150)>50
     or abs((select count(*) from _v10_test_results where case_name='v10.5' and prize_code='SNACK10')-100)>45
     or abs((select count(*) from _v10_test_results where case_name='v10.5' and prize_code='SNACK5')-150)>50 then
    raise exception 'V10.5 draw mix outside expected bounds';
  end if;
  select v10_rebalanced_total_spins,temporary_total_spins,v10_5_total_spins into standard_n,temp_n,v105_n
    from public.prize_v10_allocations where promoter_id='99000000-0000-0000-0000-000000000001' and stock_mask=31;
  if standard_n<>2000 or temp_n<>1000 or v105_n<>1000 then raise exception 'V10.5 counters were not isolated'; end if;
  if (public.set_prize_v10_temporary_mix(c.id,false)->>'temporary_mix')::boolean is distinct from false then
    raise exception 'Admin toggle did not restore standard V10';
  end if;
  select * into strict draw from public._draw_cumulative_prize(c,cfg,'99000000-0000-0000-0000-000000000001','test-restored');
  if current_setting('rio.distribution_mode',true) not like 'v10_rebalanced_stock_%' then
    raise exception 'Rollback did not restore standard V10 route';
  end if;
  select v10_rebalanced_total_spins,temporary_total_spins into standard_n,temp_n from public.prize_v10_allocations
    where promoter_id='99000000-0000-0000-0000-000000000001' and stock_mask=31;
  if standard_n<>2001 or temp_n<>1000 then raise exception 'Standard counters were not restored after rollback'; end if;
  perform public.prize_distribution_report('{}'::jsonb);
  raise notice 'PASS V10 local DB: all-five avg %, snack-only avg %, Dare/Speaker avg %, temporary avg %, Dare % Shades %, rollback counters isolated',round(avg_all,2),round(avg_snacks,2),round(avg_ds,2),round(avg_temp,2),temp_dare,temp_shades;
end $test$;

select pass('Version 10 baseline, temporary mix, and rollback integration');
select * from finish();

rollback;
