-- Restore the previous Version 9 mix for future draws.
-- Retains the revised-mix counters and report mappings so completed revised draws remain auditable.
begin;
set local lock_timeout='5s';
set local statement_timeout='60s';

do $preflight$
declare v_allocator text; v_report text;
begin
  if to_regclass('public.prize_weekend_mix_v2_allocations') is null
     or to_regprocedure('public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public.prize_distribution_report(jsonb)') is null then
    raise exception 'Revised V9 allocator is not installed; no changes committed';
  end if;
  select prosrc into v_allocator from pg_proc
    where oid=to_regprocedure('public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text)');
  select prosrc into v_report from pg_proc
    where oid=to_regprocedure('public.prize_distribution_report(jsonb)');
  if position('prize_weekend_mix_v2_allocations' in coalesce(v_allocator,''))=0
     or position('v9_v2_state_without_cards' in coalesce(v_report,''))=0 then
    raise exception 'Installed allocator/report does not match the revised V9 migration; no changes committed';
  end if;
end $preflight$;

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

    insert into public.prize_weekend_mix_allocations(campaign_id,cohort,stock_mask)
      values(p_campaign.id,v_group,v_mask) on conflict(campaign_id,cohort,stock_mask) do nothing;
    perform 1 from public.prize_weekend_mix_allocations a
      where a.campaign_id=p_campaign.id and a.cohort=v_group and a.stock_mask=v_mask for update;
    select a.total_spins+1 into v_n from public.prize_weekend_mix_allocations a
      where a.campaign_id=p_campaign.id and a.cohort=v_group and a.stock_mask=v_mask;

    truncate table _weekend_mix_candidates_20261205;
    insert into _weekend_mix_candidates_20261205(prize_id,code,target_pct,actual,unit_cost)
    select p.id,p.code,t.pct,
      case p.code when 'SNACK5' then a.snack5_awarded when 'SNACK10' then a.snack10_awarded
        when 'SHADES' then a.shades_awarded when 'RIODARE' then a.riodare_awarded
        when 'SPEAKER' then a.speaker_awarded end,
      coalesce(i.unit_cost,p.default_cost)
    from (values
      (v_five,'SNACK5',case when v_group='thane_mumbai_cards' then 15::numeric else 30::numeric end),
      (v_ten,'SNACK10',case when v_group='thane_mumbai_cards' then 15::numeric else 20::numeric end),
      (v_shades,'SHADES',case when v_group='thane_mumbai_cards' then 30::numeric else 40::numeric end),
      (v_dare,'RIODARE',case when v_group='thane_mumbai_cards' then 30::numeric else 0::numeric end),
      (v_speaker,'SPEAKER',10::numeric)
    ) as t(prize_id,code,pct)
    join public.prizes p on p.id=t.prize_id and p.code=t.code and p.is_active
    join public.prize_weekend_mix_allocations a on a.campaign_id=p_campaign.id and a.cohort=v_group and a.stock_mask=v_mask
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
    update public.prize_weekend_mix_allocations a set total_spins=v_n,
      snack5_awarded=a.snack5_awarded+case when v_won=v_five then 1 else 0 end,
      snack10_awarded=a.snack10_awarded+case when v_won=v_ten then 1 else 0 end,
      shades_awarded=a.shades_awarded+case when v_won=v_shades then 1 else 0 end,
      riodare_awarded=a.riodare_awarded+case when v_won=v_dare then 1 else 0 end,
      speaker_awarded=a.speaker_awarded+case when v_won=v_speaker then 1 else 0 end,
      updated_at=now()
      where a.campaign_id=p_campaign.id and a.cohort=v_group and a.stock_mask=v_mask;
    perform set_config('rio.distribution_version','9',true);
    perform set_config('rio.distribution_mode','weekend_mix_'||v_group,true);
    perform set_config('rio.shade_eligible_draw',case when (v_mask & 4)=4 then 'true' else 'false' end,true);
    prize_id:=v_won; unit_cost:=v_cost; total_spins:=v_n; return next; return;
  end loop;
  raise exception 'OUT_OF_STOCK' using hint='Prize inventory changed during the draw. Please retry.';
end $draw$;
revoke all on function public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text) from public,anon,authenticated;

do $verify$
declare v_allocator text; v_report text;
begin
  select prosrc into v_allocator from pg_proc
    where oid=to_regprocedure('public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text)');
  select prosrc into v_report from pg_proc
    where oid=to_regprocedure('public.prize_distribution_report(jsonb)');
  if position('public.prize_weekend_mix_allocations' in coalesce(v_allocator,''))=0
     or position('prize_weekend_mix_v2_allocations' in coalesce(v_allocator,''))>0
     or position('then 15::numeric else 30::numeric end' in v_allocator)=0
     or position('then 30::numeric else 40::numeric end' in v_allocator)=0
     or position('v9_v2_state_without_cards' in coalesce(v_report,''))=0 then
    raise exception 'Prior V9 allocator restoration failed; transaction rolled back';
  end if;
end $verify$;

commit;
