-- Standard V10 now uses 5/5/30/30/30. Keep previous allocations and
-- the temporary and V10.5 modes intact for reporting and rollback.
begin;
set local lock_timeout='5s';
set local statement_timeout='60s';

alter table public.prize_v10_allocations
  add column if not exists v10_rebalanced_total_spins integer not null default 0,
  add column if not exists v10_rebalanced_awards jsonb not null default '{}'::jsonb,
  add column if not exists v10_rebalanced_target_mix jsonb not null default '{}'::jsonb;

do $draw$
declare d text; old text; new text;
begin
  select pg_get_functiondef('public._draw_prize_version10(public.campaigns,public.prize_configs,uuid,text)'::regprocedure) into strict d;
  if position('v10_rebalanced_stock_' in d)>0 then return; end if;
  old:=$old$else case p.code when 'SNACK5' then 5 when 'SNACK10' then 15 when 'SHADES' then 35 when 'RIODARE' then 30 when 'SPEAKER' then 15 end end$old$;
  new:=$new$else case p.code when 'SNACK5' then 5 when 'SNACK10' then 5 when 'SHADES' then 30 when 'RIODARE' then 30 when 'SPEAKER' then 30 end end$new$;
  if position(old in d)=0 then raise exception 'Standard V10 target not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$when not v_temporary and v_mask=3 and p.code='SNACK5' then 65 when not v_temporary and v_mask=3 and p.code='SNACK10' then 25$old$;
  if position(old in d)=0 then raise exception 'Standard V10 snack fallback not recognized'; end if;
  d:=replace(d,old,'');
  old:=$old$if v_expected>78.75 and v_cheapest<78.75 then$old$;
  new:=$new$if (v_temporary or v_v105) and v_expected>78.75 and v_cheapest<78.75 then$new$;
  if position(old in d)=0 then raise exception 'V10 cost adjustment not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$when v_v105 then a.v10_5_total_spins else a.total_spins end+1 into v_n$old$;
  new:=$new$when v_v105 then a.v10_5_total_spins else a.v10_rebalanced_total_spins end+1 into v_n$new$;
  if position(old in d)=0 then raise exception 'V10 counter lookup not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$case when v_temporary then a.temporary_awards when v_v105 then a.v10_5_awards else a.awards end$old$;
  new:=$new$case when v_temporary then a.temporary_awards when v_v105 then a.v10_5_awards else a.v10_rebalanced_awards end$new$;
  if position(old in d)=0 then raise exception 'V10 award lookup not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$total_spins=case when not v_temporary and not v_v105 then v_n else a.total_spins end,$old$;
  new:=$new$v10_rebalanced_total_spins=case when not v_temporary and not v_v105 then v_n else a.v10_rebalanced_total_spins end,$new$;
  if position(old in d)=0 then raise exception 'V10 counter update not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$target_mix=case when not v_temporary and not v_v105 then (select coalesce(jsonb_object_agg(c.code,c.target_pct),'{}'::jsonb) from _v10_candidates c) else a.target_mix end,$old$;
  new:=$new$v10_rebalanced_target_mix=case when not v_temporary and not v_v105 then (select coalesce(jsonb_object_agg(c.code,c.target_pct),'{}'::jsonb) from _v10_candidates c) else a.v10_rebalanced_target_mix end,$new$;
  if position(old in d)=0 then raise exception 'V10 target update not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$awards=case when not v_temporary and not v_v105 then jsonb_set(a.awards,array[(select c.code from _v10_candidates c where c.prize_id=v_won)],to_jsonb(coalesce((a.awards->>(select c.code from _v10_candidates c where c.prize_id=v_won))::integer,0)+1),true) else a.awards end,$old$;
  new:=$new$v10_rebalanced_awards=case when not v_temporary and not v_v105 then jsonb_set(a.v10_rebalanced_awards,array[(select c.code from _v10_candidates c where c.prize_id=v_won)],to_jsonb(coalesce((a.v10_rebalanced_awards->>(select c.code from _v10_candidates c where c.prize_id=v_won))::integer,0)+1),true) else a.v10_rebalanced_awards end,$new$;
  if position(old in d)=0 then raise exception 'V10 award update not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$else 'v10_endgame_stock_' end||v_mask::text$old$;
  new:=$new$else 'v10_rebalanced_stock_' end||v_mask::text$new$;
  if position(old in d)=0 then raise exception 'V10 mode tag not recognized'; end if;
  execute replace(d,old,new);
end $draw$;

do $status$
declare d text; old text; new text;
begin
  select pg_get_functiondef('public.get_prize_v10_status(uuid)'::regprocedure) into strict d;
  old:=$old$else jsonb_build_object('SNACK5',5,'SNACK10',15,'SHADES',35,'RIODARE',30,'SPEAKER',15) end$old$;
  new:=$new$else jsonb_build_object('SNACK5',5,'SNACK10',5,'SHADES',30,'RIODARE',30,'SPEAKER',30) end$new$;
  if position(old in d)>0 then d:=replace(d,old,new);
  elsif position(new in d)=0 then raise exception 'V10 status target not recognized'; end if;
  execute d;
end $status$;

-- Keep old V10 awards in their original report group.
do $report$
declare d text; old text; new text;
begin
  select pg_get_functiondef('public.prize_distribution_report(jsonb)'::regprocedure) into strict d;
  if position('v10_rebalanced_stock_' in d)>0 then return; end if;
  old:=$old$when sp.distribution_version=10 and sp.distribution_mode like 'v10_endgame_stock_%%' then 'v10_endgame'$old$;
  new:=$new$when sp.distribution_version=10 and sp.distribution_mode like 'v10_rebalanced_stock_%%' then 'v10_rebalanced'
          when sp.distribution_version=10 and sp.distribution_mode like 'v10_endgame_stock_%%' then 'v10_endgame'$new$;
  if position(old in d)=0 then raise exception 'V10 report group not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$when f.rule_group_key='v10_endgame' then coalesce(($old$;
  new:=$new$when f.rule_group_key='v10_rebalanced' then coalesce((
              select (a.v10_rebalanced_target_mix->>p.code)::numeric from public.prize_v10_allocations a
              where a.campaign_id=f.campaign_id and a.promoter_id=f.promoter_id
                and a.stock_mask=split_part(f.distribution_mode,'stock_',2)::smallint
            ),0)
            when f.rule_group_key='v10_endgame' then coalesce(($new$;
  if position(old in d)=0 then raise exception 'V10 report target not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$when 'v10_endgame' then 'Version 10 · endgame · inventory-gated'$old$;
  new:=$new$when 'v10_rebalanced' then 'Version 10 · revised 30%% Shades, Cards and Speakers'
            when 'v10_endgame' then 'Version 10 · endgame · inventory-gated'$new$;
  if position(old in d)=0 then raise exception 'V10 report label not recognized'; end if;
  execute replace(d,old,new);
end $report$;
notify pgrst,'reload schema';
commit;
