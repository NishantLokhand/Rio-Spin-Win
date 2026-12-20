-- Reversible temporary Version 10 allocation mix.
begin;
set local lock_timeout='5s';
set local statement_timeout='60s';

do $preflight$
begin
  if to_regclass('public.prize_v10_allocations') is null
     or to_regprocedure('public._draw_prize_version10(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public.get_prize_v10_status(uuid)') is null then
    raise exception 'Version 10 must be installed before enabling its temporary mix';
  end if;
end $preflight$;

create table if not exists public.prize_v10_distribution_mode (
  campaign_id uuid primary key references public.campaigns(id),
  temporary_mix_enabled boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.app_users(id)
);
alter table public.prize_v10_distribution_mode enable row level security;
revoke all on public.prize_v10_distribution_mode from public,anon,authenticated;
alter table public.prize_v10_allocations
  add column if not exists temporary_total_spins integer not null default 0 check(temporary_total_spins>=0),
  add column if not exists temporary_awards jsonb not null default '{}'::jsonb,
  add column if not exists temporary_target_mix jsonb not null default '{}'::jsonb;

create or replace function public._draw_prize_version10(
  p_campaign public.campaigns,p_config public.prize_configs,p_promoter uuid,p_key text
)
returns table(prize_id uuid,unit_cost numeric,total_spins integer)
language plpgsql security definer set search_path=public,extensions as $draw$
declare
  v_mask integer; v_n integer; v_base_total numeric; v_expected numeric; v_temporary boolean;
  v_cheapest numeric; v_keep numeric; v_best numeric; v_total_weight numeric;
  v_random numeric; v_acc numeric; v_won uuid; v_cost numeric; v_item record; v_tries integer;
begin
  if p_campaign.code<>'RSW-2026' then raise exception 'VERSION10_CAMPAIGN_REQUIRED'; end if;
  perform pg_advisory_xact_lock(hashtextextended('rio_v10:'||p_campaign.id::text||':'||p_promoter::text,0));
  select coalesce((select temporary_mix_enabled from public.prize_v10_distribution_mode where campaign_id=p_campaign.id),false) into v_temporary;
  if to_regclass('pg_temp._v10_candidates') is null then
    create temporary table _v10_candidates(prize_id uuid primary key,code text not null,base_pct numeric not null,
      target_pct numeric not null default 0,actual integer not null default 0,unit_cost numeric not null,
      deficit numeric not null default 0,weight numeric not null default 0) on commit drop;
  end if;
  for v_tries in 1..10 loop
    select coalesce(sum(case p.code when 'SNACK5' then 1 when 'SNACK10' then 2 when 'SHADES' then 4 when 'RIODARE' then 8 when 'SPEAKER' then 16 else 0 end),0)::integer
      into v_mask from public.prizes p where p.is_active and p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER') and public._available(p_promoter,p.id)>0;
    if v_mask=0 then raise exception 'OUT_OF_STOCK' using hint='No prize stock is available for this promoter.'; end if;
    insert into public.prize_v10_allocations(campaign_id,promoter_id,stock_mask) values(p_campaign.id,p_promoter,v_mask) on conflict do nothing;
    perform 1 from public.prize_v10_allocations a where a.campaign_id=p_campaign.id and a.promoter_id=p_promoter and a.stock_mask=v_mask for update;
    select case when v_temporary then a.temporary_total_spins else a.total_spins end+1 into v_n
      from public.prize_v10_allocations a where a.campaign_id=p_campaign.id and a.promoter_id=p_promoter and a.stock_mask=v_mask;
    truncate table _v10_candidates;
    insert into _v10_candidates(prize_id,code,base_pct,actual,unit_cost)
    select p.id,p.code,
      case when v_temporary and v_mask=16 and p.code='SPEAKER' then 100
        when v_temporary and p.code='SNACK5' then 55 when v_temporary and p.code='SNACK10' then 5
        when v_temporary and p.code='SHADES' then 20 when v_temporary and p.code='RIODARE' then 20 when v_temporary and p.code='SPEAKER' then 0
        when not v_temporary and v_mask=3 and p.code='SNACK5' then 65 when not v_temporary and v_mask=3 and p.code='SNACK10' then 25
        else case p.code when 'SNACK5' then 5 when 'SNACK10' then 15 when 'SHADES' then 35 when 'RIODARE' then 30 when 'SPEAKER' then 15 end end,
      coalesce(((case when v_temporary then a.temporary_awards else a.awards end)->>p.code)::integer,0),coalesce(i.unit_cost,p.default_cost)
      from public.prizes p join public.prize_v10_allocations a on a.campaign_id=p_campaign.id and a.promoter_id=p_promoter and a.stock_mask=v_mask
      left join public.prize_config_items i on i.config_id=p_config.id and i.prize_id=p.id
      where p.is_active and p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER')
        and (v_mask & case p.code when 'SNACK5' then 1 when 'SNACK10' then 2 when 'SHADES' then 4 when 'RIODARE' then 8 when 'SPEAKER' then 16 end)<>0;
    select sum(c.base_pct),sum(c.base_pct*c.unit_cost)/sum(c.base_pct),min(c.unit_cost) into v_base_total,v_expected,v_cheapest from _v10_candidates c;
    update _v10_candidates set target_pct=base_pct*100/v_base_total where true;
    if v_expected>78.75 and v_cheapest<78.75 then
      v_keep:=(78.75-v_cheapest)/(v_expected-v_cheapest);
      update _v10_candidates c set target_pct=c.target_pct*v_keep+case when c.unit_cost=v_cheapest then 100*(1-v_keep) else 0 end where true;
    end if;
    select max((v_n::numeric*c.target_pct/100)-c.actual) into v_best from _v10_candidates c;
    update _v10_candidates c set deficit=(v_n::numeric*c.target_pct/100)-c.actual,
      weight=c.target_pct*exp(greatest(-4.0,least(0.0,((v_n::numeric*c.target_pct/100)-c.actual-v_best)/0.75))) where true;
    select sum(weight) into v_total_weight from _v10_candidates;
    if coalesce(v_total_weight,0)<=0 then raise exception 'OUT_OF_STOCK'; end if;
    v_random:=((('x'||encode(extensions.gen_random_bytes(6),'hex'))::bit(48)::bigint)::numeric/281474976710656)*v_total_weight;
    v_acc:=0;v_won:=null;v_cost:=null;
    for v_item in select c.prize_id,c.unit_cost,c.weight from _v10_candidates c order by c.prize_id loop
      v_acc:=v_acc+v_item.weight;if v_random<v_acc then v_won:=v_item.prize_id;v_cost:=v_item.unit_cost;exit;end if;
    end loop;
    if v_won is null then select c.prize_id,c.unit_cost into v_won,v_cost from _v10_candidates c order by c.weight desc,c.prize_id limit 1;end if;
    update public.promoter_inventory inv set reserved=inv.reserved+1,updated_at=now()
      where inv.promoter_id=p_promoter and inv.prize_id=v_won and inv.on_hand-inv.reserved>0;
    if not found then continue;end if;
    update public.prize_v10_allocations a set
      total_spins=case when not v_temporary then v_n else a.total_spins end,
      target_mix=case when not v_temporary then (select coalesce(jsonb_object_agg(c.code,c.target_pct),'{}'::jsonb) from _v10_candidates c) else a.target_mix end,
      awards=case when not v_temporary then jsonb_set(a.awards,array[(select c.code from _v10_candidates c where c.prize_id=v_won)],to_jsonb(coalesce((a.awards->>(select c.code from _v10_candidates c where c.prize_id=v_won))::integer,0)+1),true) else a.awards end,
      temporary_total_spins=case when v_temporary then v_n else a.temporary_total_spins end,
      temporary_target_mix=case when v_temporary then (select coalesce(jsonb_object_agg(c.code,c.target_pct),'{}'::jsonb) from _v10_candidates c) else a.temporary_target_mix end,
      temporary_awards=case when v_temporary then jsonb_set(a.temporary_awards,array[(select c.code from _v10_candidates c where c.prize_id=v_won)],to_jsonb(coalesce((a.temporary_awards->>(select c.code from _v10_candidates c where c.prize_id=v_won))::integer,0)+1),true) else a.temporary_awards end,
      updated_at=now() where a.campaign_id=p_campaign.id and a.promoter_id=p_promoter and a.stock_mask=v_mask;
    perform set_config('rio.distribution_version','10',true);
    perform set_config('rio.distribution_mode',case when v_temporary then 'v10_temp_mix_stock_' else 'v10_endgame_stock_' end||v_mask::text,true);
    perform set_config('rio.shade_eligible_draw',case when (v_mask&4)=4 then 'true' else 'false' end,true);
    prize_id:=v_won;unit_cost:=v_cost;total_spins:=v_n;return next;return;
  end loop;
  raise exception 'OUT_OF_STOCK' using hint='Prize inventory changed during the draw. Please retry.';
end $draw$;
revoke all on function public._draw_prize_version10(public.campaigns,public.prize_configs,uuid,text) from public,anon,authenticated;

do $report$
declare d text; old text; new text;
begin
  select pg_get_functiondef('public.prize_distribution_report(jsonb)'::regprocedure) into strict d;
  if position('v10_temp_mix' in d)=0 then
    old:=$old$when sp.distribution_version=10 and sp.distribution_mode like 'v10_endgame_stock_%%' then 'v10_endgame'$old$;
    new:=$new$when sp.distribution_version=10 and sp.distribution_mode like 'v10_temp_mix_stock_%%' then 'v10_temp_mix'
          when sp.distribution_version=10 and sp.distribution_mode like 'v10_endgame_stock_%%' then 'v10_endgame'$new$;
    if position(old in d)=0 then raise exception 'Prize Usage report V10 rule mapping not recognized'; end if;
    d:=replace(d,old,new);
    old:=$old$when f.rule_group_key='v10_endgame' then coalesce(($old$;
    new:=$new$when f.rule_group_key='v10_temp_mix' then coalesce((
            select (a.temporary_target_mix->>p.code)::numeric from public.prize_v10_allocations a
            where a.campaign_id=f.campaign_id and a.promoter_id=f.promoter_id
              and a.stock_mask=split_part(f.distribution_mode,'stock_',2)::smallint
          ),0)
          when f.rule_group_key='v10_endgame' then coalesce(($new$;
    if position(old in d)=0 then raise exception 'Prize Usage report V10 target mapping not recognized'; end if;
    d:=replace(d,old,new);
    old:=$old$when 'v10_endgame' then 'Version 10 · endgame · inventory-gated'$old$;
    new:=$new$when 'v10_temp_mix' then 'Version 10 · temporary 20%% Dare/Shades mix'
          when 'v10_endgame' then 'Version 10 · endgame · inventory-gated'$new$;
    if position(old in d)=0 then raise exception 'Prize Usage report V10 label mapping not recognized'; end if;
    d:=replace(d,old,new);
    execute d;
  end if;
end $report$;

create or replace function public.set_prize_v10_temporary_mix(p_campaign uuid,p_enabled boolean)
returns jsonb language plpgsql security definer set search_path=public as $toggle$
declare u public.app_users;
begin
  u:=public._require_staff();if u.role<>'admin' then raise exception 'ADMIN_REQUIRED';end if;
  if not exists(select 1 from public.campaigns where id=p_campaign and code='RSW-2026') then raise exception 'CAMPAIGN_NOT_FOUND';end if;
  insert into public.prize_v10_distribution_mode(campaign_id,temporary_mix_enabled,updated_at,updated_by) values(p_campaign,p_enabled,now(),u.id)
    on conflict(campaign_id) do update set temporary_mix_enabled=excluded.temporary_mix_enabled,updated_at=excluded.updated_at,updated_by=excluded.updated_by;
  return jsonb_build_object('version',10,'enabled',true,'temporary_mix',p_enabled);
end $toggle$;
revoke all on function public.set_prize_v10_temporary_mix(uuid,boolean) from public,anon;
grant execute on function public.set_prize_v10_temporary_mix(uuid,boolean) to authenticated;

create or replace function public.get_prize_v10_status(p_campaign uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $status$
declare v_temporary boolean;
begin
  perform public._require_staff();if not exists(select 1 from public.campaigns where id=p_campaign and code='RSW-2026') then raise exception 'CAMPAIGN_NOT_FOUND';end if;
  select coalesce(temporary_mix_enabled,false) into v_temporary from public.prize_v10_distribution_mode where campaign_id=p_campaign;
  return jsonb_build_object('version',10,'enabled',true,'effective',true,'temporary_mix',coalesce(v_temporary,false),'target_avg_cost',78.75,
    'all_five_mix',case when coalesce(v_temporary,false) then jsonb_build_object('SNACK5',55,'SNACK10',5,'SHADES',20,'RIODARE',20,'SPEAKER',0)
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
notify pgrst,'reload schema';
commit;
