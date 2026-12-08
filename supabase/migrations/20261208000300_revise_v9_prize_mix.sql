-- Revised Version 9 prize mix. Starts a fresh allocator epoch; prior counters, spins, stock movements, and V8 scheduling are preserved.
-- UP/Maharashtra without Rio Dare stock: Shades 45%, ₹5 20%, ₹10 20%, Speakers 15%.
-- Thane/Mumbai with Rio Dare stock: Shades 35%, Rio Dare 30%, ₹5 5%, ₹10 15%, Speakers 15%.
-- Unavailable prizes continue to be excluded and available weights proportionally rebalanced.
begin;
set local lock_timeout='5s';
set local statement_timeout='60s';

do $preflight$
declare
  v_campaign uuid;
  v_allocator text;
  v_report text;
  v_dispatcher text;
  v_existing boolean;
begin
  if to_regclass('public.campaigns') is null
     or to_regclass('public.prizes') is null
     or to_regclass('public.prize_config_items') is null
     or to_regclass('public.promoter_inventory') is null
     or to_regclass('public.prize_weekend_mix_allocations') is null
     or to_regclass('public.spins') is null
     or to_regclass('public.prize_v8_daily_awards') is null then
    raise exception 'Required campaign, inventory, V8, and allocator tables are missing; no changes committed';
  end if;
  if to_regprocedure('public._weekend_mix_group(uuid)') is null
     or to_regprocedure('public._weekend_market_rule_active(uuid)') is null
     or to_regprocedure('public._draw_prize_v8_20261029(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public._draw_cumulative_prize(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public.prize_distribution_report(jsonb)') is null then
    raise exception 'Expected Version 8/9 draw and report functions are missing; no changes committed';
  end if;
  select id into v_campaign from public.campaigns where code='RSW-2026';
  if v_campaign is null then raise exception 'RSW-2026 campaign is missing; no changes committed'; end if;
  if not exists(select 1 from public.campaigns where id=v_campaign and track_inventory is true) then
    raise exception 'RSW-2026 must remain inventory-tracked; no changes committed';
  end if;
  if (select count(*) from public.prizes where code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER') and is_active)<>5 then
    raise exception 'All five active prize types are required; no changes committed';
  end if;
  select p.prosrc into v_allocator from pg_proc p
    where p.oid=to_regprocedure('public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text)');
  v_existing := position('prize_weekend_mix_v2_allocations' in coalesce(v_allocator,''))>0;
  if v_existing then
    if position('then 5::numeric else 20::numeric end' in v_allocator)=0
       or position('then 35::numeric else 45::numeric end' in v_allocator)=0
       or position('SPEAKER'',15::numeric' in v_allocator)=0
       or position('weekend_mix_v2_' in v_allocator)=0 then
      raise exception 'A different V9 allocator revision is installed; no changes committed';
    end if;
  else
    if position('public.prize_weekend_mix_allocations' in coalesce(v_allocator,''))=0
       or position('then 15::numeric else 30::numeric end' in v_allocator)=0
       or position('then 30::numeric else 40::numeric end' in v_allocator)=0
       or position('SPEAKER'',10::numeric' in v_allocator)=0
       or position('weekend_mix_v2_' in v_allocator)>0 then
      raise exception 'Current V9 allocator differs from the expected baseline; no changes committed';
    end if;
  end if;
  select p.prosrc into v_report from pg_proc p
    where p.oid=to_regprocedure('public.prize_distribution_report(jsonb)');
  if position('v9_state_without_cards' in coalesce(v_report,''))=0
     or position('prize_weekend_mix_allocations' in coalesce(v_allocator,''))=0 then
    raise exception 'V9 report or allocator baseline is not recognized; no changes committed';
  end if;
  select p.prosrc into v_dispatcher from pg_proc p
    where p.oid=to_regprocedure('public._draw_cumulative_prize(public.campaigns,public.prize_configs,uuid,text)');
  if position('RIO_V8_DISPATCH_20261029' in coalesce(v_dispatcher,''))=0
     or position('speaker_tenth_daily' in coalesce((select prosrc from pg_proc where oid=to_regprocedure('public._draw_prize_v8_20261029(public.campaigns,public.prize_configs,uuid,text)')),''))=0 then
    raise exception 'V8 dispatch or daily speaker schedule differs from expected; no changes committed';
  end if;
end $preflight$;

create table if not exists public.prize_weekend_mix_v2_allocations (
  campaign_id uuid not null references public.campaigns(id),
  cohort text not null check(cohort in ('state_without_cards','thane_mumbai_cards')),
  stock_mask smallint not null check(stock_mask between 0 and 31),
  total_spins integer not null default 0 check(total_spins>=0),
  snack5_awarded integer not null default 0 check(snack5_awarded>=0),
  snack10_awarded integer not null default 0 check(snack10_awarded>=0),
  shades_awarded integer not null default 0 check(shades_awarded>=0),
  riodare_awarded integer not null default 0 check(riodare_awarded>=0),
  speaker_awarded integer not null default 0 check(speaker_awarded>=0),
  updated_at timestamptz not null default now(),
  primary key(campaign_id,cohort,stock_mask),
  check(total_spins=snack5_awarded+snack10_awarded+shades_awarded+riodare_awarded+speaker_awarded)
);
alter table public.prize_weekend_mix_v2_allocations enable row level security;
revoke all on public.prize_weekend_mix_v2_allocations from public,anon,authenticated;

create or replace function public._draw_prize_weekend_mix_20261205(
  p_campaign public.campaigns,p_config public.prize_configs,p_promoter uuid,p_key text
)
returns table(prize_id uuid,unit_cost numeric,total_spins integer)
language plpgsql security definer set search_path=public,extensions as $draw$
declare
  v_group text;
  v_five uuid; v_ten uuid; v_shades uuid; v_dare uuid; v_speaker uuid;
  v_mask integer; v_n integer; v_best numeric; v_total_weight numeric; v_random numeric; v_acc numeric;
  v_item record; v_won uuid; v_cost numeric; v_attempt integer;
begin
  if p_campaign.code<>'RSW-2026' then
    return query select d.* from public._draw_prize_pre_v8_20261029(p_campaign,p_config,p_promoter,p_key) d;
    return;
  end if;
  -- Same campaign lock as activation/end; no draw can straddle the rollback.
  perform pg_advisory_xact_lock_shared(hashtextextended('rio_weekend_market:'||p_campaign.id::text,0));
  if not public._weekend_market_rule_active(p_promoter) then
    return query select d.* from public._draw_prize_pre_v8_20261029(p_campaign,p_config,p_promoter,p_key) d;
    return;
  end if;

  select id into v_five from public.prizes where code='SNACK5' and is_active;
  select id into v_ten from public.prizes where code='SNACK10' and is_active;
  select id into v_shades from public.prizes where code='SHADES' and is_active;
  select id into v_dare from public.prizes where code='RIODARE' and is_active;
  select id into v_speaker from public.prizes where code='SPEAKER' and is_active;
  if v_five is null or v_ten is null or v_shades is null or v_dare is null or v_speaker is null then
    raise exception 'NO_PRIZE_CONFIG' using hint='A prize type required by the active statewide rule is not configured.';
  end if;

  create temporary table if not exists _weekend_mix_candidates_20261205 (
    prize_id uuid primary key, code text not null, target_pct numeric not null,
    actual integer not null, unit_cost numeric not null, weight numeric not null default 0,
    deficit numeric not null default 0
  ) on commit drop;

  for v_attempt in 1..10 loop
    -- Re-evaluate location and available card stock after a failed reservation.
    v_group:=public._weekend_mix_group(p_promoter);
    if v_group is null then
      return query select d.* from public._draw_prize_pre_v8_20261029(p_campaign,p_config,p_promoter,p_key) d;
      return;
    end if;
    select coalesce(sum(case when p.code='SNACK5' then 1 when p.code='SNACK10' then 2
      when p.code='SHADES' then 4 when p.code='RIODARE' then 8 when p.code='SPEAKER' then 16 else 0 end),0)::integer
      into v_mask
      from public.prizes p
      where p.is_active and p.code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER')
        and (not p_campaign.track_inventory or public._available(p_promoter,p.id)>0)
        and (p.code<>'RIODARE' or v_group='thane_mumbai_cards');

    insert into public.prize_weekend_mix_v2_allocations(campaign_id,cohort,stock_mask)
      values(p_campaign.id,v_group,v_mask) on conflict(campaign_id,cohort,stock_mask) do nothing;
    perform 1 from public.prize_weekend_mix_v2_allocations a
      where a.campaign_id=p_campaign.id and a.cohort=v_group and a.stock_mask=v_mask for update;
    select a.total_spins+1 into v_n from public.prize_weekend_mix_v2_allocations a
      where a.campaign_id=p_campaign.id and a.cohort=v_group and a.stock_mask=v_mask;

    truncate table _weekend_mix_candidates_20261205;
    insert into _weekend_mix_candidates_20261205(prize_id,code,target_pct,actual,unit_cost)
    select p.id,p.code,t.pct,
      case p.code when 'SNACK5' then a.snack5_awarded when 'SNACK10' then a.snack10_awarded
        when 'SHADES' then a.shades_awarded when 'RIODARE' then a.riodare_awarded
        when 'SPEAKER' then a.speaker_awarded end,
      coalesce(i.unit_cost,p.default_cost)
    from (values
      (v_five,'SNACK5',case when v_group='thane_mumbai_cards' then 5::numeric else 20::numeric end),
      (v_ten,'SNACK10',case when v_group='thane_mumbai_cards' then 15::numeric else 20::numeric end),
      (v_shades,'SHADES',case when v_group='thane_mumbai_cards' then 35::numeric else 45::numeric end),
      (v_dare,'RIODARE',case when v_group='thane_mumbai_cards' then 30::numeric else 0::numeric end),
      (v_speaker,'SPEAKER',15::numeric)
    ) as t(prize_id,code,pct)
    join public.prizes p on p.id=t.prize_id and p.code=t.code and p.is_active
    join public.prize_weekend_mix_v2_allocations a on a.campaign_id=p_campaign.id and a.cohort=v_group and a.stock_mask=v_mask
    left join public.prize_config_items i on i.prize_id=p.id and i.config_id=p_config.id
    where t.pct>0 and (not p_campaign.track_inventory or public._available(p_promoter,p.id)>0);

    if not exists(select 1 from _weekend_mix_candidates_20261205) then
      raise exception 'OUT_OF_STOCK' using hint='No prize in the applicable regional mix is available.';
    end if;
    select max((v_n::numeric*c.target_pct/s.total_pct)-c.actual) into v_best
      from _weekend_mix_candidates_20261205 c
      cross join lateral(select sum(target_pct) as total_pct from _weekend_mix_candidates_20261205) s;
    if coalesce(v_best,-999999)=-999999 then raise exception 'OUT_OF_STOCK'; end if;
    update _weekend_mix_candidates_20261205 c
      set deficit=(v_n::numeric*c.target_pct/s.total_pct)-c.actual,
          weight=c.target_pct*exp(greatest(-4.0,least(0.0,((v_n::numeric*c.target_pct/s.total_pct)-c.actual-v_best)/0.75)))
      from (select sum(target_pct) as total_pct from _weekend_mix_candidates_20261205) s
      where c.prize_id is not null;
    select sum(weight) into v_total_weight from _weekend_mix_candidates_20261205;
    if coalesce(v_total_weight,0)<=0 then raise exception 'OUT_OF_STOCK'; end if;
    v_random:=((('x'||encode(extensions.gen_random_bytes(6),'hex'))::bit(48)::bigint)::numeric/281474976710656)*v_total_weight;
    v_acc:=0; v_won:=null; v_cost:=null;
    for v_item in select c.prize_id,c.unit_cost,c.weight from _weekend_mix_candidates_20261205 c order by c.prize_id loop
      v_acc:=v_acc+v_item.weight;
      if v_random<v_acc then v_won:=v_item.prize_id; v_cost:=v_item.unit_cost; exit; end if;
    end loop;
    if v_won is null then
      select c.prize_id,c.unit_cost into v_won,v_cost from _weekend_mix_candidates_20261205 c order by c.weight desc,c.prize_id limit 1;
    end if;

    if p_campaign.track_inventory then
      update public.promoter_inventory inv set reserved=inv.reserved+1,updated_at=now()
        where inv.promoter_id=p_promoter and inv.prize_id=v_won and inv.on_hand-inv.reserved>0;
      if not found then continue; end if;
    end if;
    update public.prize_weekend_mix_v2_allocations a set total_spins=v_n,
      snack5_awarded=a.snack5_awarded+case when v_won=v_five then 1 else 0 end,
      snack10_awarded=a.snack10_awarded+case when v_won=v_ten then 1 else 0 end,
      shades_awarded=a.shades_awarded+case when v_won=v_shades then 1 else 0 end,
      riodare_awarded=a.riodare_awarded+case when v_won=v_dare then 1 else 0 end,
      speaker_awarded=a.speaker_awarded+case when v_won=v_speaker then 1 else 0 end,
      updated_at=now()
      where a.campaign_id=p_campaign.id and a.cohort=v_group and a.stock_mask=v_mask;
    perform set_config('rio.distribution_version','9',true);
    perform set_config('rio.distribution_mode','weekend_mix_v2_'||v_group,true);
    perform set_config('rio.shade_eligible_draw',case when (v_mask & 4)=4 then 'true' else 'false' end,true);
    prize_id:=v_won; unit_cost:=v_cost; total_spins:=v_n; return next; return;
  end loop;
  raise exception 'OUT_OF_STOCK' using hint='Prize inventory changed during the draw. Please retry.';
end $draw$;
revoke all on function public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text) from public,anon,authenticated;

create or replace function public.prize_distribution_report(p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $report$
declare
  u public.app_users;
  f jsonb := coalesce(p_filters, '{}'::jsonb);
  result jsonb;
begin
  u := public._require_staff();
  select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into f
    from jsonb_each(f) where value not in ('""'::jsonb,'null'::jsonb);

  execute format($query$
    with filtered as (
      select sp.*,
        case
          when sp.distribution_version=9 and sp.distribution_mode='weekend_mix_v2_state_without_cards'
            then 'v9_v2_state_without_cards'
          when sp.distribution_version=9 and sp.distribution_mode='weekend_mix_state_without_cards'
            then 'v9_state_without_cards'
          when sp.distribution_version=9 and sp.distribution_mode='weekend_mix_v2_thane_mumbai_cards'
            then 'v9_v2_thane_mumbai_cards'
          when sp.distribution_version=9 and sp.distribution_mode='weekend_mix_thane_mumbai_cards'
            then 'v9_thane_mumbai_cards'
          when sp.distribution_version=8 and sp.distribution_mode in ('speaker_eighth_weekend','speaker_tenth_daily')
            then 'v8_scheduled_speaker'
          when sp.distribution_version=7 and sp.distribution_mode='snacks' then 'v7_snacks'
          when sp.distribution_version=7 and sp.distribution_mode='shades' then 'v7_shades'
          when sp.distribution_version=7 and sp.distribution_mode='no_snack5' then 'v7_no_snack5'
          when sp.distribution_version=7 and sp.distribution_mode='no_snack5_no_shades' then 'v7_no_snack5_no_shades'
          else 'existing_rules'
        end as rule_group_key
      from public.spins sp
      join public.report_sales_resolved s on s.id=sp.sale_id
      where sp.redemption_status <> 'not_redeemed' and %s
    ), totals as (
      select rule_group_key,count(*)::numeric as spin_count,
             coalesce(sum(prize_cost),0) as giveaway_cost
        from filtered group by rule_group_key
    ), actual as (
      select rule_group_key,prize_id,count(*) as quantity,
             sum(prize_cost) as total_cost,
             count(*) filter(where redemption_status='handed_over') as handed,
             count(*) filter(where redemption_status='pending') as pending,
             max(prize_name) as label,avg(prize_cost) as unit_cost
        from filtered group by rule_group_key,prize_id
    ), targets as (
      select f.rule_group_key,i.prize_id,
        sum(case
          when f.rule_group_key='v9_v2_state_without_cards' then
            case p.code when 'SNACK5' then 20 when 'SNACK10' then 20 when 'SHADES' then 45 when 'SPEAKER' then 15 else 0 end
          when f.rule_group_key='v9_state_without_cards' then
            case p.code when 'SNACK5' then 30 when 'SNACK10' then 20 when 'SHADES' then 40 when 'SPEAKER' then 10 else 0 end
          when f.rule_group_key='v9_v2_thane_mumbai_cards' then
            case p.code when 'SNACK5' then 5 when 'SNACK10' then 15 when 'SHADES' then 35 when 'RIODARE' then 30 when 'SPEAKER' then 15 else 0 end
          when f.rule_group_key='v9_thane_mumbai_cards' then
            case p.code when 'SNACK5' then 15 when 'SNACK10' then 15 when 'SHADES' then 30 when 'RIODARE' then 30 when 'SPEAKER' then 10 else 0 end
          when f.rule_group_key='v8_scheduled_speaker' then case p.code when 'SPEAKER' then 100 else 0 end
          when f.rule_group_key='v7_snacks' then case p.code when 'SNACK5' then 5 when 'SNACK10' then 95 else 0 end
          when f.rule_group_key='v7_shades' then case p.code when 'SNACK5' then 6 when 'SNACK10' then 90 when 'SHADES' then 4 else 0 end
          when f.rule_group_key='v7_no_snack5' then case p.code when 'SNACK10' then 96 when 'SHADES' then 4 else 0 end
          when f.rule_group_key='v7_no_snack5_no_shades' then case p.code when 'SNACK10' then 100 else 0 end
          when f.shade_eligible_at_draw is true then
            case p.code when 'SNACK5' then 70 when 'SNACK10' then 24 when 'SHADES' then 6 else 0 end
          when f.shade_eligible_at_draw is false then
            case p.code when 'SNACK5' then 75 when 'SNACK10' then 25 else 0 end
          when f.allocation_phase='snack_launch' then
            case p.code when 'SNACK5' then 85 when 'SNACK10' then 15 else 0 end
          else coalesce(nullif(i.percentage,0),case when pc.pool_size>0 then i.quantity::numeric/pc.pool_size*100.0 else 0 end)
        end) as target_points
      from filtered f
      join public.prize_config_items i on i.config_id=f.config_id
      join public.prize_configs pc on pc.id=f.config_id
      join public.prizes p on p.id=i.prize_id
      group by f.rule_group_key,i.prize_id
    ), prize_groups as (
      select rule_group_key,prize_id from actual
      union
      select rule_group_key,prize_id from targets
    ), catalog as (
      select g.rule_group_key,
        case g.rule_group_key
          when 'v9_v2_state_without_cards' then 'Version 9 · revised mix · UP/Maharashtra · no Rio Dare stock'
          when 'v9_state_without_cards' then 'Version 9 · previous mix · UP/Maharashtra · no Rio Dare stock'
          when 'v9_v2_thane_mumbai_cards' then 'Version 9 · revised mix · Thane/Mumbai · Rio Dare stock'
          when 'v9_thane_mumbai_cards' then 'Version 9 · previous mix · Thane/Mumbai · Rio Dare stock'
          when 'v8_scheduled_speaker' then 'Version 8 · scheduled speaker spin'
          when 'v7_snacks' then 'Version 7 · snack-only stock'
          when 'v7_shades' then 'Version 7 · shades stock'
          when 'v7_no_snack5' then 'Version 7 · no ₹5 stock, shades available'
          when 'v7_no_snack5_no_shades' then 'Version 7 · no ₹5 or shades stock'
          else 'Existing rules'
        end as rule_group_label,
        p.id as prize_id,p.code as prize_code,p.name as label,p.sort_order,
        coalesce(a.quantity,0) as quantity,coalesce(a.unit_cost,p.default_cost) as unit_cost,
        coalesce(a.total_cost,0) as total_cost,coalesce(a.handed,0) as handed,
        coalesce(a.pending,0) as pending,coalesce(t.target_points,0) as target_points,
        coalesce(n.spin_count,0) as spin_count,coalesce(n.giveaway_cost,0) as group_giveaway_cost
      from prize_groups g
      join public.prizes p on p.id=g.prize_id and p.is_active
      join totals n on n.rule_group_key=g.rule_group_key
      left join actual a on a.rule_group_key=g.rule_group_key and a.prize_id=g.prize_id
      left join targets t on t.rule_group_key=g.rule_group_key and t.prize_id=g.prize_id
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'key',c.rule_group_key||':'||c.prize_id::text,
      'rule_group_key',c.rule_group_key,'rule_group_label',c.rule_group_label,
      'chart_label',c.label||' · '||c.rule_group_label,
      'prize_id',c.prize_id,'prize_code',c.prize_code,'label',c.label,
      'quantity',c.quantity,'unit_cost',round(c.unit_cost,2),'total_cost',c.total_cost,
      'target_pct',case when c.spin_count>0 then round(c.target_points/c.spin_count,2) else 0 end,
      'target_count',case when c.spin_count>0 then round(c.target_points/100.0,1) else 0 end,
      'pct',case when c.spin_count>0 then round(c.quantity::numeric*100.0/c.spin_count,2) else 0 end,
      'variance_pct',case when c.spin_count>0 then round(c.quantity::numeric*100.0/c.spin_count-c.target_points/c.spin_count,2) else 0 end,
      'handed_over',c.handed,'pending',c.pending,'total_spins',c.spin_count,
      'giveaway_cost',c.group_giveaway_cost,
      'avg_giveaway_cost',case when c.spin_count>0 then round(c.group_giveaway_cost/c.spin_count,2) else 0 end
    ) order by c.rule_group_label,c.sort_order),'[]'::jsonb)
      from catalog c
  $query$,public._sales_where()) into result using f,(u.role='admin'),u.id;
  return result;
end $report$;
revoke all on function public.prize_distribution_report(jsonb) from public,anon;
grant execute on function public.prize_distribution_report(jsonb) to authenticated;

do $verify$
declare
  v_allocator text;
  v_report text;
  v_rls boolean;
begin
  select p.prosrc into v_allocator from pg_proc p
    where p.oid=to_regprocedure('public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text)');
  select p.prosrc into v_report from pg_proc p
    where p.oid=to_regprocedure('public.prize_distribution_report(jsonb)');
  select c.relrowsecurity into v_rls from pg_class c where c.oid='public.prize_weekend_mix_v2_allocations'::regclass;
  if position('public.prize_weekend_mix_v2_allocations' in coalesce(v_allocator,''))=0
     or position('then 5::numeric else 20::numeric end' in v_allocator)=0
     or position('then 35::numeric else 45::numeric end' in v_allocator)=0
     or position('SPEAKER'',15::numeric' in v_allocator)=0
     or position('weekend_mix_v2_' in v_allocator)=0
     or position('v9_v2_state_without_cards' in coalesce(v_report,''))=0
     or position('v9_v2_thane_mumbai_cards' in coalesce(v_report,''))=0
     or position('then 45 when ''SPEAKER'' then 15' in v_report)=0
     or position('when ''SNACK5'' then 5' in v_report)=0
     or v_rls is distinct from true then
    raise exception 'V9 revised mix verification failed; transaction rolled back';
  end if;
end $verify$;

notify pgrst,'reload schema';
commit;
