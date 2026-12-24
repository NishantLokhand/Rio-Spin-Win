-- Add V10.5 alongside both existing V10 modes. Preserve the selected mode.
begin;
set local lock_timeout='5s';
set local statement_timeout='60s';

do $preflight$
begin
  if to_regclass('public.prize_v10_distribution_mode') is null
     or to_regclass('public.prize_v10_allocations') is null
     or to_regprocedure('public._draw_prize_version10(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public.get_prize_v10_status(uuid)') is null
     or to_regprocedure('public.prize_distribution_report(jsonb)') is null then
    raise exception 'Install the V10 and temporary mix migrations before V10.5';
  end if;
end $preflight$;

alter table public.prize_v10_distribution_mode
  add column if not exists active_mode text not null default 'v10';
update public.prize_v10_distribution_mode set active_mode='temporary_20'
  where active_mode='v10' and temporary_mix_enabled;
do $constraint$
begin
  if not exists(select 1 from pg_constraint where conrelid='public.prize_v10_distribution_mode'::regclass
      and conname='prize_v10_distribution_mode_active_mode_check') then
    alter table public.prize_v10_distribution_mode add constraint prize_v10_distribution_mode_active_mode_check
      check(active_mode in ('v10','temporary_20','v10_5'));
  end if;
end $constraint$;
alter table public.prize_v10_allocations
  add column if not exists v10_5_total_spins integer not null default 0,
  add column if not exists v10_5_awards jsonb not null default '{}'::jsonb,
  add column if not exists v10_5_target_mix jsonb not null default '{}'::jsonb;

-- Extend the installed allocator only if every expected section is present.
do $draw$
declare d text; old text; new text; old_mix text; new_mix text;
begin
  select pg_get_functiondef('public._draw_prize_version10(public.campaigns,public.prize_configs,uuid,text)'::regprocedure) into strict d;
  old:=$old$v_mask integer; v_n integer; v_base_total numeric; v_expected numeric; v_temporary boolean;$old$;
  new:=$new$v_mask integer; v_n integer; v_base_total numeric; v_expected numeric; v_temporary boolean; v_v105 boolean; v_mode text;$new$;
  if position(old in d)=0 then raise exception 'V10 declaration not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$select coalesce((select temporary_mix_enabled from public.prize_v10_distribution_mode where campaign_id=p_campaign.id),false) into v_temporary;$old$;
  new:=$new$select coalesce((select active_mode from public.prize_v10_distribution_mode where campaign_id=p_campaign.id),'v10') into v_mode;
  v_temporary:=v_mode='temporary_20'; v_v105:=v_mode='v10_5';$new$;
  if position(old in d)=0 then raise exception 'V10 mode lookup not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$select case when v_temporary then a.temporary_total_spins else a.total_spins end+1 into v_n$old$;
  new:=$new$select case when v_temporary then a.temporary_total_spins when v_v105 then a.v10_5_total_spins else a.total_spins end+1 into v_n$new$;
  if position(old in d)=0 then raise exception 'V10 counter lookup not recognized'; end if;
  d:=replace(d,old,new);
  old_mix:=$old$case when v_temporary and v_mask=16 and p.code='SPEAKER' then 100
        when v_temporary and p.code='SNACK5' then 35 when v_temporary and p.code='SNACK10' then 20
        when v_temporary and p.code='SHADES' then 20 when v_temporary and p.code='RIODARE' then 20 when v_temporary and p.code='SPEAKER' then 5
        when not v_temporary and v_mask=3 and p.code='SNACK5' then 65 when not v_temporary and v_mask=3 and p.code='SNACK10' then 25
        else case p.code when 'SNACK5' then 5 when 'SNACK10' then 15 when 'SHADES' then 35 when 'RIODARE' then 30 when 'SPEAKER' then 15 end end$old$;
  new_mix:=$new$case when v_temporary and v_mask=16 and p.code='SPEAKER' then 100
        when v_temporary and p.code='SNACK5' then 35 when v_temporary and p.code='SNACK10' then 20
        when v_temporary and p.code='SHADES' then 20 when v_temporary and p.code='RIODARE' then 20 when v_temporary and p.code='SPEAKER' then 5
        when v_v105 and p.code='SNACK5' then 15 when v_v105 and p.code='SNACK10' then 10
        when v_v105 and p.code='SHADES' then 30 when v_v105 and p.code='RIODARE' then 30 when v_v105 and p.code='SPEAKER' then 15
        when not v_temporary and v_mask=3 and p.code='SNACK5' then 65 when not v_temporary and v_mask=3 and p.code='SNACK10' then 25
        else case p.code when 'SNACK5' then 5 when 'SNACK10' then 15 when 'SHADES' then 35 when 'RIODARE' then 30 when 'SPEAKER' then 15 end end$new$;
  if position(old_mix in d)=0 then raise exception 'V10 target mix not recognized'; end if;
  d:=replace(d,old_mix,new_mix);
  old:=$old$coalesce(((case when v_temporary then a.temporary_awards else a.awards end)->>p.code)::integer,0)$old$;
  new:=$new$coalesce(((case when v_temporary then a.temporary_awards when v_v105 then a.v10_5_awards else a.awards end)->>p.code)::integer,0)$new$;
  if position(old in d)=0 then raise exception 'V10 award lookup not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$total_spins=case when not v_temporary then v_n else a.total_spins end,$old$;
  new:=$new$total_spins=case when not v_temporary and not v_v105 then v_n else a.total_spins end,
      v10_5_total_spins=case when v_v105 then v_n else a.v10_5_total_spins end,
      v10_5_target_mix=case when v_v105 then (select coalesce(jsonb_object_agg(c.code,c.target_pct),'{}'::jsonb) from _v10_candidates c) else a.v10_5_target_mix end,
      v10_5_awards=case when v_v105 then jsonb_set(a.v10_5_awards,array[(select c.code from _v10_candidates c where c.prize_id=v_won)],to_jsonb(coalesce((a.v10_5_awards->>(select c.code from _v10_candidates c where c.prize_id=v_won))::integer,0)+1),true) else a.v10_5_awards end,$new$;
  if position(old in d)=0 then raise exception 'V10 allocation update not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$target_mix=case when not v_temporary then$old$;
  new:=$new$target_mix=case when not v_temporary and not v_v105 then$new$;
  if position(old in d)=0 then raise exception 'V10 target update not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$awards=case when not v_temporary then$old$;
  new:=$new$awards=case when not v_temporary and not v_v105 then$new$;
  if position(old in d)=0 then raise exception 'V10 award update not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$perform set_config('rio.distribution_mode',case when v_temporary then 'v10_temp_mix_stock_' else 'v10_endgame_stock_' end||v_mask::text,true);$old$;
  new:=$new$perform set_config('rio.distribution_mode',case when v_temporary then 'v10_temp_mix_stock_' when v_v105 then 'v10_5_stock_' else 'v10_endgame_stock_' end||v_mask::text,true);$new$;
  if position(old in d)=0 then raise exception 'V10 mode tag not recognized'; end if;
  execute replace(d,old,new);
end $draw$;

create or replace function public.set_prize_v10_distribution_mode(p_campaign uuid,p_mode text)
returns jsonb language plpgsql security definer set search_path=public as $set_mode$
declare u public.app_users; v_mode text:=lower(btrim(coalesce(p_mode,'')));
begin
  u:=public._require_staff(); if u.role<>'admin' then raise exception 'ADMIN_REQUIRED'; end if;
  if v_mode not in ('v10','temporary_20','v10_5') then raise exception 'INVALID_V10_MODE'; end if;
  if not exists(select 1 from public.campaigns where id=p_campaign and code='RSW-2026') then raise exception 'CAMPAIGN_NOT_FOUND'; end if;
  insert into public.prize_v10_distribution_mode(campaign_id,temporary_mix_enabled,active_mode,updated_at,updated_by)
    values(p_campaign,v_mode='temporary_20',v_mode,now(),u.id)
    on conflict(campaign_id) do update set temporary_mix_enabled=excluded.temporary_mix_enabled,
      active_mode=excluded.active_mode,updated_at=excluded.updated_at,updated_by=excluded.updated_by;
  return jsonb_build_object('version',10,'enabled',true,'active_mode',v_mode,'temporary_mix',v_mode='temporary_20');
end $set_mode$;
revoke all on function public.set_prize_v10_distribution_mode(uuid,text) from public,anon;
grant execute on function public.set_prize_v10_distribution_mode(uuid,text) to authenticated;

create or replace function public.set_prize_v10_temporary_mix(p_campaign uuid,p_enabled boolean)
returns jsonb language plpgsql security definer set search_path=public as $legacy$
begin
  return public.set_prize_v10_distribution_mode(p_campaign,case when p_enabled then 'temporary_20' else 'v10' end);
end $legacy$;
revoke all on function public.set_prize_v10_temporary_mix(uuid,boolean) from public,anon;
grant execute on function public.set_prize_v10_temporary_mix(uuid,boolean) to authenticated;

create or replace function public.get_prize_v10_status(p_campaign uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $status$
declare v_mode text;
begin
  perform public._require_staff();
  if not exists(select 1 from public.campaigns where id=p_campaign and code='RSW-2026') then raise exception 'CAMPAIGN_NOT_FOUND'; end if;
  select active_mode into v_mode from public.prize_v10_distribution_mode where campaign_id=p_campaign;
  v_mode:=coalesce(v_mode,'v10');
  return jsonb_build_object('version',10,'enabled',true,'effective',true,'active_mode',v_mode,
    'temporary_mix',v_mode='temporary_20','target_avg_cost',78.75,
    'all_five_mix',case v_mode
      when 'temporary_20' then jsonb_build_object('SNACK5',35,'SNACK10',20,'SHADES',20,'RIODARE',20,'SPEAKER',5)
      when 'v10_5' then jsonb_build_object('SNACK5',15,'SNACK10',10,'SHADES',30,'RIODARE',30,'SPEAKER',15)
      else jsonb_build_object('SNACK5',5,'SNACK10',15,'SHADES',35,'RIODARE',30,'SPEAKER',15) end,
    'states',jsonb_build_array('Uttar Pradesh','Maharashtra'),
    'active_promoters',(select count(distinct u.id) from public.app_users u
      left join public.promoters pr on pr.user_id=u.id left join public.states s on s.id=pr.home_state_id
      left join public.org_people op on op.auth_user_id=u.id and op.active and op.designation='PROMOTER'
      where u.role='promoter' and u.is_active and regexp_replace(lower(coalesce(nullif(btrim(op.state_raw),''),s.name,'')),'[^a-z]','','g') in ('up','uttarpradesh','mh','maharashtra')),
    'promoters_with_stock',(select count(distinct i.promoter_id) from public.promoter_inventory i
      join public.app_users u on u.id=i.promoter_id and u.role='promoter' and u.is_active
      left join public.promoters pr on pr.user_id=u.id left join public.states s on s.id=pr.home_state_id
      left join public.org_people op on op.auth_user_id=u.id and op.active and op.designation='PROMOTER'
      join public.prizes p on p.id=i.prize_id and p.is_active and p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER')
      where i.on_hand-i.reserved>0 and regexp_replace(lower(coalesce(nullif(btrim(op.state_raw),''),s.name,'')),'[^a-z]','','g') in ('up','uttarpradesh','mh','maharashtra')));
end $status$;
revoke all on function public.get_prize_v10_status(uuid) from public,anon;
grant execute on function public.get_prize_v10_status(uuid) to authenticated;

do $report$
declare d text; old text; new text;
begin
  select pg_get_functiondef('public.prize_distribution_report(jsonb)'::regprocedure) into strict d;
  old:=$old$when sp.distribution_version=10 and sp.distribution_mode like 'v10_temp_mix_stock_%%' then 'v10_temp_mix'$old$;
  new:=$new$when sp.distribution_version=10 and sp.distribution_mode like 'v10_5_stock_%%' then 'v10_5'
          when sp.distribution_version=10 and sp.distribution_mode like 'v10_temp_mix_stock_%%' then 'v10_temp_mix'$new$;
  if position(old in d)=0 then raise exception 'V10 report group not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$when f.rule_group_key='v10_temp_mix' then coalesce(($old$;
  new:=$new$when f.rule_group_key='v10_5' then coalesce((
            select (a.v10_5_target_mix->>p.code)::numeric from public.prize_v10_allocations a
            where a.campaign_id=f.campaign_id and a.promoter_id=f.promoter_id
              and a.stock_mask=split_part(f.distribution_mode,'stock_',2)::smallint
          ),0)
          when f.rule_group_key='v10_temp_mix' then coalesce(($new$;
  if position(old in d)=0 then raise exception 'V10 report target not recognized'; end if;
  d:=replace(d,old,new);
  old:=$old$when 'v10_temp_mix' then 'Version 10 · temporary 20%% Dare/Shades mix'$old$;
  new:=$new$when 'v10_5' then 'Version 10.5 · 30%% Shades/Dare mix'
          when 'v10_temp_mix' then 'Version 10 · temporary 20%% Dare/Shades mix'$new$;
  if position(old in d)=0 then raise exception 'V10 report label not recognized'; end if;
  execute replace(d,old,new);
end $report$;
notify pgrst,'reload schema';
commit;
