-- Version 10: inventory-gated endgame distribution for all RSW-2026 markets.
-- The all-five base mix costs ₹78.75 per spin. For a promoter's available
-- stock profile, missing prizes are removed and the remaining weights are
-- normalized. If that profile still exceeds the target, weights blend toward
-- the cheapest available prize where mathematically possible.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

do $preflight$
begin
  if to_regclass('public.campaigns') is null
     or to_regclass('public.prizes') is null
     or to_regclass('public.prize_config_items') is null
     or to_regclass('public.promoter_inventory') is null
     or to_regclass('public.spins') is null
     or to_regprocedure('public._available(uuid,uuid)') is null
     or to_regprocedure('public._draw_cumulative_prize(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public._stock_problem_pre_v8_20261029(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public._draw_prize_pre_v8_20261029(public.campaigns,public.prize_configs,uuid,text)') is null then
    raise exception 'Required campaign, inventory, and draw objects are missing; no changes committed';
  end if;
  if not exists(select 1 from public.campaigns where code='RSW-2026' and track_inventory) then
    raise exception 'Inventory-tracked RSW-2026 campaign is required; no changes committed';
  end if;
  if (select count(*) from public.prizes where code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER') and is_active) <> 5 then
    raise exception 'All five active prize types are required; no changes committed';
  end if;
end $preflight$;

update public.campaigns set target_cost_per_spin=78.75,updated_at=now()
where code='RSW-2026' and target_cost_per_spin is distinct from 78.75;

do $disable_prior_versions$
declare v_campaign uuid;
begin
  select id into strict v_campaign from public.campaigns where code='RSW-2026';
  if to_regclass('public.prize_v7_settings') is not null then
    update public.prize_v7_settings set enabled=false,updated_at=now() where campaign_id=v_campaign;
  end if;
  if to_regclass('public.prize_v8_settings') is not null then
    update public.prize_v8_settings set enabled=false,updated_at=now() where campaign_id=v_campaign;
  end if;
  -- prize_v8_users is campaign-agnostic; the campaign-scoped V8 setting
  -- above disables this campaign without changing other campaigns.
  if to_regclass('public.prize_weekend_market_settings') is not null then
    update public.prize_weekend_market_settings set enabled=false,updated_at=now()
     where campaign_id=v_campaign;
  end if;
end $disable_prior_versions$;

create table if not exists public.prize_v10_allocations (
  campaign_id uuid not null references public.campaigns(id),
  promoter_id uuid not null references public.app_users(id),
  stock_mask smallint not null check(stock_mask between 1 and 31),
  total_spins integer not null default 0 check(total_spins >= 0),
  awards jsonb not null default '{}'::jsonb,
  target_mix jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key(campaign_id,promoter_id,stock_mask)
);
alter table public.prize_v10_allocations add column if not exists target_mix jsonb not null default '{}'::jsonb;
alter table public.prize_v10_allocations enable row level security;
revoke all on public.prize_v10_allocations from public,anon,authenticated;

create or replace function public._draw_prize_version10(
  p_campaign public.campaigns,p_config public.prize_configs,p_promoter uuid,p_key text
)
returns table(prize_id uuid,unit_cost numeric,total_spins integer)
language plpgsql security definer set search_path=public,extensions as $draw$
declare
  v_mask integer; v_n integer; v_base_total numeric; v_expected numeric;
  v_cheapest numeric; v_keep numeric; v_best numeric; v_weight numeric;
  v_total_weight numeric; v_random numeric; v_acc numeric;
  v_won uuid; v_cost numeric; v_item record; v_tries integer;
begin
  if p_campaign.code <> 'RSW-2026' then
    raise exception 'VERSION10_CAMPAIGN_REQUIRED';
  end if;
  -- Serialize inventory profile and allocator counters for this promoter.
  perform pg_advisory_xact_lock(hashtextextended('rio_v10:'||p_campaign.id::text||':'||p_promoter::text,0));
  if to_regclass('pg_temp._v10_candidates') is null then
    create temporary table _v10_candidates (
      prize_id uuid primary key, code text not null, base_pct numeric not null,
      target_pct numeric not null default 0, actual integer not null default 0,
      unit_cost numeric not null, deficit numeric not null default 0,
      weight numeric not null default 0
    ) on commit drop;
  end if;

  for v_tries in 1..10 loop
    select coalesce(sum(case p.code when 'SNACK5' then 1 when 'SNACK10' then 2 when 'SHADES' then 4
      when 'RIODARE' then 8 when 'SPEAKER' then 16 else 0 end),0)::integer
      into v_mask
      from public.prizes p
     where p.is_active and p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER')
       and public._available(p_promoter,p.id)>0;
    if v_mask=0 then raise exception 'OUT_OF_STOCK' using hint='No prize stock is available for this promoter.'; end if;

    insert into public.prize_v10_allocations(campaign_id,promoter_id,stock_mask)
      values(p_campaign.id,p_promoter,v_mask) on conflict do nothing;
    perform 1 from public.prize_v10_allocations a
      where a.campaign_id=p_campaign.id and a.promoter_id=p_promoter and a.stock_mask=v_mask for update;
    select a.total_spins+1 into v_n from public.prize_v10_allocations a
      where a.campaign_id=p_campaign.id and a.promoter_id=p_promoter and a.stock_mask=v_mask;

    truncate table _v10_candidates;
    insert into _v10_candidates(prize_id,code,base_pct,actual,unit_cost)
    select p.id,p.code,
      case when v_mask=3 and p.code='SNACK5' then 65
           when v_mask=3 and p.code='SNACK10' then 25
           else case p.code when 'SNACK5' then 5 when 'SNACK10' then 15 when 'SHADES' then 35
                     when 'RIODARE' then 30 when 'SPEAKER' then 15 end end,
      coalesce((a.awards->>p.code)::integer,0),coalesce(i.unit_cost,p.default_cost)
      from public.prizes p
      join public.prize_v10_allocations a on a.campaign_id=p_campaign.id and a.promoter_id=p_promoter and a.stock_mask=v_mask
      left join public.prize_config_items i on i.config_id=p_config.id and i.prize_id=p.id
     where p.is_active and p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER')
       and (v_mask & case p.code when 'SNACK5' then 1 when 'SNACK10' then 2 when 'SHADES' then 4
              when 'RIODARE' then 8 when 'SPEAKER' then 16 end) <> 0;

    select sum(c.base_pct),sum(c.base_pct*c.unit_cost)/sum(c.base_pct),min(c.unit_cost)
      into v_base_total,v_expected,v_cheapest from _v10_candidates c;
    update _v10_candidates set target_pct=base_pct*100/v_base_total where true;
    if v_expected > 78.75 and v_cheapest < 78.75 then
      v_keep:=(78.75-v_cheapest)/(v_expected-v_cheapest);
      update _v10_candidates c set target_pct=c.target_pct*v_keep+
        case when c.unit_cost=v_cheapest then 100*(1-v_keep) else 0 end where true;
    end if;

    select max((v_n::numeric*c.target_pct/100)-c.actual) into v_best from _v10_candidates c;
    update _v10_candidates c set deficit=(v_n::numeric*c.target_pct/100)-c.actual,
      weight=c.target_pct*exp(greatest(-4.0,least(0.0,((v_n::numeric*c.target_pct/100)-c.actual-v_best)/0.75))) where true;
    select sum(weight) into v_total_weight from _v10_candidates;
    if coalesce(v_total_weight,0)<=0 then raise exception 'OUT_OF_STOCK'; end if;
    v_random:=((('x'||encode(extensions.gen_random_bytes(6),'hex'))::bit(48)::bigint)::numeric/281474976710656)*v_total_weight;
    v_acc:=0; v_won:=null; v_cost:=null;
    for v_item in select c.prize_id,c.code,c.unit_cost,c.weight from _v10_candidates c order by c.prize_id loop
      v_acc:=v_acc+v_item.weight;
      if v_random<v_acc then v_won:=v_item.prize_id; v_cost:=v_item.unit_cost; exit; end if;
    end loop;
    if v_won is null then
      select c.prize_id,c.unit_cost into v_won,v_cost from _v10_candidates c order by c.weight desc,c.prize_id limit 1;
    end if;
    update public.promoter_inventory inv set reserved=inv.reserved+1,updated_at=now()
      where inv.promoter_id=p_promoter and inv.prize_id=v_won and inv.on_hand-inv.reserved>0;
    if not found then continue; end if;
    update public.prize_v10_allocations a set total_spins=v_n,
      target_mix=(select coalesce(jsonb_object_agg(c.code,c.target_pct),'{}'::jsonb) from _v10_candidates c),
      awards=jsonb_set(a.awards,array[(select code from _v10_candidates where _v10_candidates.prize_id=v_won)],
        to_jsonb(coalesce((a.awards->>(select code from _v10_candidates where _v10_candidates.prize_id=v_won))::integer,0)+1),true),
      updated_at=now()
      where a.campaign_id=p_campaign.id and a.promoter_id=p_promoter and a.stock_mask=v_mask;
    perform set_config('rio.distribution_version','10',true);
    perform set_config('rio.distribution_mode','v10_endgame_stock_'||v_mask::text,true);
    perform set_config('rio.shade_eligible_draw',case when (v_mask & 4)=4 then 'true' else 'false' end,true);
    prize_id:=v_won; unit_cost:=v_cost; total_spins:=v_n; return next; return;
  end loop;
  raise exception 'OUT_OF_STOCK' using hint='Prize inventory changed during the draw. Please retry.';
end $draw$;
revoke all on function public._draw_prize_version10(public.campaigns,public.prize_configs,uuid,text) from public,anon,authenticated;

create or replace function public._stock_problem(c public.campaigns,p_config public.prize_configs,p_promoter uuid,p_key text)
returns text language plpgsql stable security definer set search_path=public as $stock$
begin
  if c.code='RSW-2026' then
    if exists(select 1 from public.prizes p where p.is_active and p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER')
      and public._available(p_promoter,p.id)>0) then return null; end if;
    return 'all prizes';
  end if;
  return public._stock_problem_pre_v8_20261029(c,p_config,p_promoter,p_key);
end $stock$;
revoke all on function public._stock_problem(public.campaigns,public.prize_configs,uuid,text) from public,anon,authenticated;

create or replace function public._draw_cumulative_prize(
  p_campaign public.campaigns,p_config public.prize_configs,p_promoter uuid,p_key text
)
returns table(prize_id uuid,unit_cost numeric,total_spins integer)
language plpgsql security definer set search_path=public,extensions as $dispatch$
begin
  if p_campaign.code='RSW-2026' then
    return query select d.* from public._draw_prize_version10(p_campaign,p_config,p_promoter,p_key) d;
  else
    return query select d.* from public._draw_prize_pre_v8_20261029(p_campaign,p_config,p_promoter,p_key) d;
  end if;
end $dispatch$;
revoke all on function public._draw_cumulative_prize(public.campaigns,public.prize_configs,uuid,text) from public,anon,authenticated;

-- Keep the existing Prize Usage report useful for Version 10 stock profiles.
-- Older history remains grouped under its original rule labels.
do $report$
declare v_def text;
begin
  select pg_get_functiondef('public.prize_distribution_report(jsonb)'::regprocedure) into v_def;
  if position('v10_endgame' in v_def)>0 then return; end if;
  if position('when sp.distribution_version=9' in v_def)=0 then
    raise warning 'V10 allocator installed, but Prize Usage report is not the expected V9 revision; report enhancement skipped';
    return;
  end if;
  v_def:=replace(v_def,
$old$when sp.distribution_version=9 and sp.distribution_mode='weekend_mix_v2_state_without_cards'$old$,
$new$when sp.distribution_version=10 and sp.distribution_mode like 'v10_endgame_stock_%%' then 'v10_endgame'
          when sp.distribution_version=9 and sp.distribution_mode='weekend_mix_v2_state_without_cards'$new$);
  v_def:=replace(v_def,
$old$when f.rule_group_key='v9_v2_state_without_cards' then$old$,
$new$when f.rule_group_key='v10_endgame' then coalesce((
            select (a.target_mix->>p.code)::numeric from public.prize_v10_allocations a
            where a.campaign_id=f.campaign_id and a.promoter_id=f.promoter_id
              and a.stock_mask=split_part(f.distribution_mode,'stock_',2)::smallint
          ),0)
          when f.rule_group_key='v9_v2_state_without_cards' then$new$);
  v_def:=replace(v_def,
  $old$when 'v9_v2_state_without_cards' then 'Version 9 · revised mix · UP/Maharashtra · no Rio Dare stock'$old$,
  $new$when 'v10_endgame' then 'Version 10 · endgame · inventory-gated'
          when 'v9_v2_state_without_cards' then 'Version 9 · revised mix · UP/Maharashtra · no Rio Dare stock'$new$);
  if position('v10_endgame' in v_def)=0 then
    raise exception 'Could not install Version 10 Prize Usage report mapping; no changes committed';
  end if;
  execute v_def;
end $report$;

create or replace function public.get_prize_v10_status(p_campaign uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $status$
declare r jsonb;
begin
  perform public._require_staff();
  if not exists(select 1 from public.campaigns where id=p_campaign and code='RSW-2026') then
    raise exception 'CAMPAIGN_NOT_FOUND';
  end if;
  select jsonb_build_object(
    'version',10,'enabled',true,'effective',true,'target_avg_cost',78.75,
    'all_five_mix',jsonb_build_object('SNACK5',5,'SNACK10',15,'SHADES',35,'RIODARE',30,'SPEAKER',15),
    'states',jsonb_build_array('Uttar Pradesh','Maharashtra'),
    'active_promoters',(select count(distinct u.id) from public.app_users u
      left join public.promoters pr on pr.user_id=u.id
      left join public.states s on s.id=pr.home_state_id
      left join public.org_people op on op.auth_user_id=u.id and op.active and op.designation='PROMOTER'
      where u.role='promoter' and u.is_active and
        regexp_replace(lower(coalesce(nullif(btrim(op.state_raw),''),s.name,'')),'[^a-z]','','g') in ('up','uttarpradesh','mh','maharashtra')),
    'promoters_with_stock',(select count(distinct i.promoter_id) from public.promoter_inventory i
      join public.app_users u on u.id=i.promoter_id and u.role='promoter' and u.is_active
      left join public.promoters pr on pr.user_id=u.id
      left join public.states s on s.id=pr.home_state_id
      left join public.org_people op on op.auth_user_id=u.id and op.active and op.designation='PROMOTER'
      join public.prizes p on p.id=i.prize_id and p.is_active and p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER')
      where i.on_hand-i.reserved>0 and
        regexp_replace(lower(coalesce(nullif(btrim(op.state_raw),''),s.name,'')),'[^a-z]','','g') in ('up','uttarpradesh','mh','maharashtra'))
  ) into r;
  return r;
end $status$;
revoke all on function public.get_prize_v10_status(uuid) from public,anon;
grant execute on function public.get_prize_v10_status(uuid) to authenticated;

notify pgrst,'reload schema';
commit;
