-- Replace the statewide 30/50/20 mix and fixed V8 speaker schedule for
-- Maharashtra and Uttar Pradesh with the two requested inventory-aware mixes.
-- The existing admin end button remains the operational rollback: ending the
-- rule returns future draws to the existing V6/V7/V8 paths. No settings,
-- completed spins, inventory balances, or prior allocation rows are changed.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

do $preflight$
declare
  v_campaign uuid;
  v_source text;
  v_track_inventory boolean;
  v_up integer;
  v_mh integer;
begin
  if to_regclass('public.prize_weekend_market_settings') is null
     or to_regclass('public.prize_weekend_market_allocations') is null
     or to_regclass('public.prize_v8_users') is null
     or to_regclass('public.prize_v8_daily_awards') is null
     or to_regclass('public.prizes') is null
     or to_regclass('public.prize_config_items') is null
     or to_regclass('public.promoter_inventory') is null
     or to_regclass('public.spins') is null then
    raise exception 'Required statewide, V8, prize, inventory, or spin tables are missing; no changes committed';
  end if;
  if to_regprocedure('public._weekend_market_rule_state(uuid)') is null
     or to_regprocedure('public._weekend_market_rule_active(uuid)') is null
     or to_regprocedure('public._v8_user_enabled(uuid,uuid)') is null
     or to_regprocedure('public._v8_speaker_due(uuid,uuid)') is null
     or to_regprocedure('public._stock_problem_pre_v8_20261029(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public._draw_prize_pre_v8_20261029(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public._draw_prize_v8_20261029(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public._draw_cumulative_prize(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public.get_prize_weekend_market_status(uuid)') is null
     or to_regprocedure('public.get_prize_v8_status(uuid)') is null
     or to_regprocedure('public.report_v8_speaker_users(date)') is null then
    raise exception 'Expected current V6/V7/V8 and statewide functions are missing; no changes committed';
  end if;
  select id into v_campaign from public.campaigns where code='RSW-2026';
  if v_campaign is null then raise exception 'RSW-2026 campaign is missing; no changes committed'; end if;
  select track_inventory into v_track_inventory from public.campaigns where id=v_campaign;
  if v_track_inventory is distinct from true then raise exception 'RSW-2026 must remain inventory-tracked; no changes committed'; end if;
  if not exists(select 1 from public.prize_weekend_market_settings where campaign_id=v_campaign) then
    raise exception 'Statewide admin toggle row is missing; no changes committed';
  end if;
  select p.prosrc into v_source from pg_proc p
    where p.oid=to_regprocedure('public._draw_cumulative_prize(public.campaigns,public.prize_configs,uuid,text)');
  if position('RIO_V8_DISPATCH_20261029' in coalesce(v_source,''))=0 then
    raise exception 'Expected RPC-facing V8 dispatch marker is missing; no changes committed';
  end if;
  select count(*) filter(where public._weekend_market_rule_state(u.id)='Maharashtra'),
         count(*) filter(where public._weekend_market_rule_state(u.id)='Uttar Pradesh')
    into v_mh,v_up
    from public.app_users u where u.role='promoter' and u.is_active;
  if coalesce(v_mh,0)=0 or coalesce(v_up,0)=0 then
    raise exception 'Both active mapped states must exist (Maharashtra %, Uttar Pradesh %); no changes committed',coalesce(v_mh,0),coalesce(v_up,0);
  end if;
  if (select count(*) from public.prizes where code in ('SNACK5','SNACK10','SHADES','RIODARE','SPEAKER') and is_active)<>5 then
    raise exception 'Active SNACK5, SNACK10, SHADES, RIODARE, and SPEAKER catalogue entries are required; no changes committed';
  end if;
end $preflight$;

-- The new allocator starts fresh cumulative counters for the replacement mix;
-- old counters are retained for audit and rollback history.
create table if not exists public.prize_weekend_mix_allocations (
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
alter table public.prize_weekend_mix_allocations enable row level security;
revoke all on public.prize_weekend_mix_allocations from public,anon,authenticated;

create or replace function public._weekend_mix_group(p_user uuid)
returns text language plpgsql stable security definer set search_path=public as $group$
declare
  v_state text;
  v_market text;
  v_dare uuid;
begin
  v_state:=public._weekend_market_rule_state(p_user);
  if v_state not in ('Maharashtra','Uttar Pradesh') then return null; end if;
  select regexp_replace(upper(coalesce(nullif(btrim(op.market_override),''),op.market_raw,'')),'[^A-Z0-9]','','g')
    into v_market
    from public.org_people op where op.auth_user_id=p_user and op.designation='PROMOTER' limit 1;
  select p.id into v_dare from public.prizes p where p.code='RIODARE' and p.is_active;
  if v_state='Maharashtra' and v_market in ('THANE','MUMBAI') and v_dare is not null
     and public._available(p_user,v_dare)>0 then
    return 'thane_mumbai_cards';
  end if;
  -- The statewide no-card mix applies only when the user has no Dare Card
  -- stock. Card-stock users outside Thane/Mumbai remain on current rules.
  if v_dare is null or public._available(p_user,v_dare)<=0 then return 'state_without_cards'; end if;
  return null;
end $group$;
revoke all on function public._weekend_mix_group(uuid) from public,anon,authenticated;

create or replace function public._weekend_mix_has_stock(p_user uuid)
returns boolean language plpgsql stable security definer set search_path=public as $stock$
declare
  v_group text;
  v_any boolean;
begin
  v_group:=public._weekend_mix_group(p_user);
  if v_group is null then return false; end if;
  select exists(
    select 1 from public.prizes p
    where p.is_active
      and p.code in ('SNACK5','SNACK10','SHADES','SPEAKER')
      and public._available(p_user,p.id)>0
  ) or (v_group='thane_mumbai_cards' and exists(
    select 1 from public.prizes p where p.code='RIODARE' and p.is_active and public._available(p_user,p.id)>0
  )) into v_any;
  return coalesce(v_any,false);
end $stock$;
revoke all on function public._weekend_mix_has_stock(uuid) from public,anon,authenticated;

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
  perform pg_advisory_xact_lock(hashtextextended('rio_weekend_market:'||p_campaign.id::text,0));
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

-- Inventory readiness must match the actual prize list for the selected mix.
create or replace function public._stock_problem(c public.campaigns,p_config public.prize_configs,p_promoter uuid,p_key text)
returns text language plpgsql stable security definer set search_path=public as $stock$
begin
  if c.code='RSW-2026' and public._weekend_market_rule_active(p_promoter)
     and public._weekend_mix_group(p_promoter) is not null then
    if public._weekend_mix_has_stock(p_promoter) then return null; end if;
    return 'all applicable prizes';
  end if;
  if c.code='RSW-2026' and public._v8_speaker_due(c.id,p_promoter) and exists(
    select 1 from public.prizes p where p.code='SPEAKER' and p.is_active and public._available(p_promoter,p.id)>0
  ) then return null; end if;
  return public._stock_problem_pre_v8_20261029(c,p_config,p_promoter,p_key);
end $stock$;
revoke all on function public._stock_problem(public.campaigns,public.prize_configs,uuid,text) from public,anon,authenticated;

-- Route every covered user through the percentage mix before checking the old
-- fixed-spin V8 award. Outside these cohorts V8 and V6/V7 remain unchanged.
create or replace function public._draw_prize_v8_20261029(
  p_campaign public.campaigns,p_config public.prize_configs,p_promoter uuid,p_key text
)
returns table(prize_id uuid,unit_cost numeric,total_spins integer)
language plpgsql security definer set search_path=public,extensions as $draw$
declare v_speaker uuid; v_cost numeric; v_today date:=public.ist_today(); v_total integer;
begin
  if p_campaign.code='RSW-2026' and public._weekend_market_rule_active(p_promoter)
     and public._weekend_mix_group(p_promoter) is not null then
    return query select d.* from public._draw_prize_weekend_mix_20261205(p_campaign,p_config,p_promoter,p_key) d;
    return;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rio_v8:'||p_promoter::text||':'||v_today::text,0));
  if public._weekend_market_rule_active(p_promoter) then
    perform pg_advisory_xact_lock(hashtextextended('rio_weekend_market:'||p_campaign.id::text,0));
  end if;
  if public._v8_speaker_due(p_campaign.id,p_promoter) then
    select p.id,coalesce(i.unit_cost,p.default_cost) into v_speaker,v_cost
      from public.prizes p left join public.prize_config_items i on i.prize_id=p.id and i.config_id=p_config.id
      where p.code='SPEAKER' and p.is_active;
    if v_speaker is not null then
      update public.promoter_inventory inv set reserved=inv.reserved+1,updated_at=now()
        where inv.promoter_id=p_promoter and inv.prize_id=v_speaker and inv.on_hand-inv.reserved>0;
      if found then
        insert into public.prize_v8_daily_awards(user_id,biz_date,campaign_id,prize_id)
          values(p_promoter,v_today,p_campaign.id,v_speaker);
        perform set_config('rio.distribution_version','8',true);
        perform set_config('rio.distribution_mode',case when public._weekend_market_rule_active(p_promoter)
          then 'speaker_eighth_weekend' else 'speaker_tenth_daily' end,true);
        perform set_config('rio.shade_eligible_draw','na',true);
        select count(*)::integer+1 into v_total from public.spins sp
          where sp.promoter_id=p_promoter and sp.campaign_id=p_campaign.id and sp.biz_date=v_today;
        prize_id:=v_speaker; unit_cost:=v_cost; total_spins:=v_total; return next; return;
      end if;
    end if;
  end if;
  if p_campaign.code='RSW-2026' and public._weekend_market_rule_active(p_promoter) then
    return query select d.* from public._draw_prize_weekend_market_20261127(p_campaign,p_config,p_promoter,p_key) d;
    return;
  end if;
  return query select d.* from public._draw_prize_pre_v8_20261029(p_campaign,p_config,p_promoter,p_key) d;
end $draw$;
revoke all on function public._draw_prize_v8_20261029(public.campaigns,public.prize_configs,uuid,text) from public,anon,authenticated;

create or replace function public._draw_cumulative_prize(
  p_campaign public.campaigns,p_config public.prize_configs,p_promoter uuid,p_key text
)
returns table(prize_id uuid,unit_cost numeric,total_spins integer)
language plpgsql security definer set search_path=public,extensions as $dispatch$
begin
  -- RIO_V8_DISPATCH_20261029 remains the sole RPC-facing dispatcher.
  if p_campaign.code='RSW-2026' and public._weekend_market_rule_active(p_promoter)
     and public._weekend_mix_group(p_promoter) is not null then
    return query select d.* from public._draw_prize_weekend_mix_20261205(p_campaign,p_config,p_promoter,p_key) d;
  elsif public._v8_user_enabled(p_campaign.id,p_promoter) then
    return query select d.* from public._draw_prize_v8_20261029(p_campaign,p_config,p_promoter,p_key) d;
  elsif p_campaign.code='RSW-2026' and public._weekend_market_rule_active(p_promoter) then
    return query select d.* from public._draw_prize_weekend_market_20261127(p_campaign,p_config,p_promoter,p_key) d;
  else
    return query select d.* from public._draw_prize_pre_v8_20261029(p_campaign,p_config,p_promoter,p_key) d;
  end if;
end $dispatch$;
revoke all on function public._draw_cumulative_prize(public.campaigns,public.prize_configs,uuid,text) from public,anon,authenticated;

-- Admin status preserves legacy response keys for cached clients and adds a
-- clear rule marker that the new UI requires before showing the new percentages.
create or replace function public.get_prize_weekend_market_status(p_campaign uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $status$
declare r jsonb;
begin
  perform public._require_staff();
  select jsonb_build_object(
    'mix_version',2,'enabled',s.enabled,
    'effective',s.enabled and s.starts_at is not null and now()>=s.starts_at and (s.ends_at is null or now()<s.ends_at),
    'starts_at',s.starts_at,'ends_at',s.ends_at,'speaker_spin_number',null,
    'states',jsonb_build_array('Uttar Pradesh','Maharashtra'),
    'markets',jsonb_build_array('Thane','Mumbai'),
    'state_users',(select count(*) from public.app_users u where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is not null),
    'market_users',(select count(*) from public.app_users u where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is not null),
    'state_without_cards_users',(select count(*) from public.app_users u where u.role='promoter' and u.is_active and public._weekend_mix_group(u.id)='state_without_cards'),
    'thane_mumbai_cards_users',(select count(*) from public.app_users u where u.role='promoter' and u.is_active and public._weekend_mix_group(u.id)='thane_mumbai_cards'),
    'other_state_card_users',(select count(*) from public.app_users u where u.role='promoter' and u.is_active
      and public._weekend_market_rule_state(u.id) is not null and public._weekend_mix_group(u.id) is null),
    'v8_selected_state_users',(select count(*) from public.app_users u join public.prize_v8_users v on v.user_id=u.id and v.enabled
      where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is not null),
    'v8_selected_market_users',(select count(*) from public.app_users u join public.prize_v8_users v on v.user_id=u.id and v.enabled
      where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is not null),
    'v8_selected_other_or_unmapped_users',(select count(*) from public.app_users u join public.prize_v8_users v on v.user_id=u.id and v.enabled
      where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is null),
    'speakers_awarded_today',(select count(*) from public.spins sp join public.prizes p on p.id=sp.prize_id
      where sp.campaign_id=p_campaign and sp.biz_date=public.ist_today() and p.code='SPEAKER'
        and sp.distribution_mode like 'weekend_mix_%' and public._weekend_market_rule_state(sp.promoter_id) is not null),
    'statewide_rule','40% sunglasses / 30% ₹5 snacks / 20% ₹10 snacks / 10% speakers; no Rio Dare prize in this group',
    'thane_mumbai_rule','30% sunglasses / 30% Rio Dare Cards / 15% ₹5 snacks / 15% ₹10 snacks / 10% speakers',
    'stock_rule','Only in-stock prize types can be won; unavailable shares are redistributed proportionally among that draw’s in-stock prizes',
    'speaker_rule','Speakers are part of the 10% percentage mix for covered users; no separate fixed-spin speaker schedule'
  ) into r from public.prize_weekend_market_settings s where s.campaign_id=p_campaign;
  return r;
end $status$;

create or replace function public.get_prize_v8_status(p_campaign uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $status$
declare r jsonb;
begin
  perform public._require_staff();
  select jsonb_build_object(
    'speaker_spin_number',10,'enabled',s.enabled,'starts_on',s.starts_on,'expires_on',s.expires_on,
    'effective',s.enabled and public.ist_today()>=s.starts_on and (s.expires_on is null or public.ist_today()<=s.expires_on),
    'selected_users',(select count(*) from public.prize_v8_users where enabled),
    'speakers_awarded_today',(select count(*) from public.spins sp join public.prizes p on p.id=sp.prize_id
      join public.prize_v8_users v on v.user_id=sp.promoter_id and v.enabled
      where sp.campaign_id=p_campaign and sp.biz_date=public.ist_today() and p.code='SPEAKER'),
    'statewide_mix_effective',exists(select 1 from public.prize_weekend_market_settings ws
      where ws.campaign_id=p_campaign and ws.enabled and ws.starts_at is not null and now()>=ws.starts_at
        and (ws.ends_at is null or now()<ws.ends_at))
  ) into r from public.prize_v8_settings s where s.campaign_id=p_campaign;
  return r;
end $status$;

-- Keep the existing V8 report truthful when a selected user wins a speaker
-- through the percentage mix (those wins are intentionally not daily_awards).
create or replace function public.report_v8_speaker_users(p_date date default public.ist_today())
returns jsonb language plpgsql stable security definer set search_path=public as $report$
declare r jsonb;
begin
  perform public._require_staff();
  select coalesce(jsonb_agg(to_jsonb(q) order by q.full_name),'[]'::jsonb) into r from (
    select v.user_id,u.full_name,p_date as date,v.reported_speakers,
      coalesce((select op.state_raw from public.org_people op where op.auth_user_id=u.id limit 1),'') as state,
      coalesce((select coalesce(nullif(btrim(op.market_override),''),op.market_raw) from public.org_people op where op.auth_user_id=u.id limit 1),'') as city,
      coalesce((select op.area_raw from public.org_people op where op.auth_user_id=u.id limit 1),'') as area,
      coalesce((select pi.on_hand-pi.reserved from public.promoter_inventory pi join public.prizes p on p.id=pi.prize_id where pi.promoter_id=u.id and p.code='SPEAKER'),0) as speakers_remaining,
      sp.spins as spins_today,
      case when p_date=public.ist_today() and public._weekend_market_rule_active(u.id)
        and public._weekend_mix_group(u.id) is not null then null else 10 end as speaker_spin_number,
      coalesce(mix_count.count,0) + case when a.spin_id is not null then 1 else 0 end as speaker_awards,
      case when a.spin_id is not null or coalesce(mix_count.count,0)>0
        then 'Speaker awarded ('||(coalesce(mix_count.count,0)+case when a.spin_id is not null then 1 else 0 end)::text||')'
        when p_date=public.ist_today() and sp.spins>=10 then 'Tenth spin passed / no V8 speaker'
        when p_date=public.ist_today() and public._v8_user_enabled(c.id,u.id) then 'Waiting for tenth spin'
        else 'No speaker recorded' end as status,
      case when coalesce(mix_count.count,0)>0 then mix_spin.id else a.spin_id end as spin_id,
      case when coalesce(mix_count.count,0)>0 then mix_spin.spin_code else legacy_spin.spin_code end as spin_code,
      case when coalesce(mix_count.count,0)>0 then mix_spin.created_at else legacy_spin.created_at end as awarded_at,
      case when coalesce(mix_count.count,0)>0 then mix_spin.redemption_status else legacy_spin.redemption_status end as redemption_status,
      public._v7_distribution_mode(u.id) is not null as ordinary_v7
    from public.prize_v8_users v join public.app_users u on u.id=v.user_id
    join public.campaigns c on c.code='RSW-2026'
    left join public.prize_v8_daily_awards a on a.user_id=v.user_id and a.biz_date=p_date
    left join public.spins legacy_spin on legacy_spin.id=a.spin_id
    left join lateral(select s.id,s.spin_code,s.created_at,s.redemption_status from public.spins s
      join public.prizes p on p.id=s.prize_id
      where s.promoter_id=u.id and s.campaign_id=c.id and s.biz_date=p_date and p.code='SPEAKER'
        and s.distribution_mode like 'weekend_mix_%' order by s.created_at desc limit 1) mix_spin on true
    left join lateral(select count(*)::integer as count from public.spins s join public.prizes p on p.id=s.prize_id
      where s.promoter_id=u.id and s.campaign_id=c.id and s.biz_date=p_date and p.code='SPEAKER'
        and s.distribution_mode like 'weekend_mix_%') mix_count on true
    left join lateral(select count(*) as spins from public.spins s where s.promoter_id=u.id and s.campaign_id=c.id and s.biz_date=p_date) sp on true
    where v.enabled
  ) q;
  return r;
end $report$;

revoke all on function public.get_prize_weekend_market_status(uuid),public.get_prize_v8_status(uuid),public.report_v8_speaker_users(date) from public,anon,authenticated;
grant execute on function public.get_prize_weekend_market_status(uuid),public.get_prize_v8_status(uuid),public.report_v8_speaker_users(date) to authenticated;

do $verify$
declare v_campaign uuid; v_settings_before record; v_settings_after record; v_source text;
begin
  select id into v_campaign from public.campaigns where code='RSW-2026';
  select enabled,starts_at,ends_at into v_settings_before from public.prize_weekend_market_settings where campaign_id=v_campaign;
  if to_regprocedure('public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public._weekend_mix_group(uuid)') is null then
    raise exception 'New mix allocator or cohort classifier is missing; transaction rolled back';
  end if;
  select p.prosrc into v_source from pg_proc p where p.oid=to_regprocedure('public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text)');
  if position('SNACK5' in v_source)=0 or position('SNACK10' in v_source)=0 or position('SHADES' in v_source)=0
     or position('RIODARE' in v_source)=0 or position('SPEAKER' in v_source)=0
     or position('weekend_mix_' in v_source)=0 then
    raise exception 'New prize mix definition failed static verification; transaction rolled back';
  end if;
  select enabled,starts_at,ends_at into v_settings_after from public.prize_weekend_market_settings where campaign_id=v_campaign;
  if v_settings_before.enabled is distinct from v_settings_after.enabled
     or v_settings_before.starts_at is distinct from v_settings_after.starts_at
     or v_settings_before.ends_at is distinct from v_settings_after.ends_at then
    raise exception 'Existing admin toggle/window changed unexpectedly; transaction rolled back';
  end if;
end $verify$;

notify pgrst,'reload schema';
commit;
