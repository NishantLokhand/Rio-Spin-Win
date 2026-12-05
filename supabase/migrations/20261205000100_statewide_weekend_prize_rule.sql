-- Expand the existing 50/20/30 temporary prize rule to all Maharashtra and
-- Uttar Pradesh regions. It starts when this migration is applied and remains
-- active until an administrator ends it from Prize Structure.
-- Existing cumulative allocations and completed spins are deliberately kept.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

do $preflight$
declare
  v_campaign uuid;
  v_draw_source text;
  v_mh integer;
  v_up integer;
begin
  if to_regclass('public.prize_weekend_market_settings') is null
     or to_regclass('public.prize_weekend_market_allocations') is null
     or to_regclass('public.app_users') is null
     or to_regclass('public.promoters') is null
     or to_regclass('public.org_people') is null
     or to_regclass('public.states') is null
     or to_regclass('public.prize_v8_users') is null
     or to_regclass('public.prize_v8_daily_awards') is null then
    raise exception 'The existing weekend rule or required user geography tables are missing; no changes committed';
  end if;
  if to_regprocedure('public._draw_prize_weekend_market_20261127(public.campaigns,public.prize_configs,uuid,text)') is null
     or to_regprocedure('public._weekend_market_rule_active(uuid)') is null
     or to_regprocedure('public.get_prize_weekend_market_status(uuid)') is null
     or to_regprocedure('public.set_prize_weekend_market_enabled(uuid,boolean)') is null
     or to_regprocedure('public._v8_user_enabled(uuid,uuid)') is null then
    raise exception 'The installed weekend/V8 function set is incomplete; no changes committed';
  end if;

  select id into v_campaign from public.campaigns where code='RSW-2026';
  if v_campaign is null then raise exception 'RSW-2026 campaign not found; no changes committed'; end if;
  -- Use the allocator's lock so schema/scope activation cannot overlap a draw.
  perform pg_advisory_xact_lock(hashtextextended('rio_weekend_market:'||v_campaign::text,0));

  select p.prosrc into v_draw_source
  from pg_proc p
  where p.oid=to_regprocedure('public._draw_prize_weekend_market_20261127(public.campaigns,public.prize_configs,uuid,text)');
  if position('50::numeric' in coalesce(v_draw_source,''))=0
     or position('20::numeric' in coalesce(v_draw_source,''))=0
     or position('30::numeric' in coalesce(v_draw_source,''))=0
     or position('75::numeric' in coalesce(v_draw_source,''))=0
     or position('25::numeric' in coalesce(v_draw_source,''))=0 then
    raise exception 'Expected 50/20/30 allocation and 75/25 no-sunglasses fallback were not found; no changes committed';
  end if;

  -- Require a clean state mapping for both regions before enabling the rule.
  select count(*) filter (where x.state_code in ('MH','MAHARASHTRA','MAHARASHTRAROM')),
         count(*) filter (where x.state_code in ('UP','UTTARPRADESH'))
    into v_mh,v_up
  from (
    select u.id,
      case
        when pr.home_state_id is not null then regexp_replace(upper(coalesce(st.code,'')),'[^A-Z0-9]','','g')
        else regexp_replace(upper(coalesce(op.state_raw,'')),'[^A-Z0-9]','','g')
      end as state_code
    from public.app_users u
    left join public.promoters pr on pr.user_id=u.id
    left join public.states st on st.id=pr.home_state_id
    left join public.org_people op on op.auth_user_id=u.id and op.designation='PROMOTER'
    where u.role='promoter' and u.is_active
  ) x
  where x.state_code in ('MH','MAHARASHTRA','MAHARASHTRAROM','UP','UTTARPRADESH');

  if coalesce(v_mh,0)=0 or coalesce(v_up,0)=0 then
    raise exception 'Active Maharashtra and Uttar Pradesh users must both be present; found Maharashtra=%, Uttar Pradesh=%; no changes committed',coalesce(v_mh,0),coalesce(v_up,0);
  end if;

  if not exists(
    select 1 from public.prize_weekend_market_settings s
    where s.campaign_id=v_campaign
      and s.ends_at=make_timestamptz(2026,11,30,0,0,0,'Asia/Kolkata')
  ) then
    raise exception 'Expected the prior Nov 30 weekend-rule expiry row; it may already have been manually changed. Inspect status before applying; no changes committed';
  end if;
end $preflight$;

-- Make null end time mean “continues until an admin ends it”.
alter table public.prize_weekend_market_settings alter column ends_at drop not null;
alter table public.prize_weekend_market_settings
  drop constraint if exists prize_weekend_market_settings_check;
alter table public.prize_weekend_market_settings
  add constraint prize_weekend_market_settings_check
  check (starts_at is null or ends_at is null or starts_at < ends_at);

create or replace function public._weekend_market_rule_state(p_user uuid)
returns text
language sql stable security definer set search_path=public as $state$
  select case
    when pr.home_state_id is not null then
      case regexp_replace(upper(coalesce(st.code,'')),'[^A-Z0-9]','','g')
        when 'MH' then 'Maharashtra'
        when 'UP' then 'Uttar Pradesh'
        else null
      end
    else
      case regexp_replace(upper(coalesce(op.state_raw,'')),'[^A-Z0-9]','','g')
        when 'MH' then 'Maharashtra'
        when 'MAHARASHTRA' then 'Maharashtra'
        when 'MAHARASHTRAROM' then 'Maharashtra'
        when 'UP' then 'Uttar Pradesh'
        when 'UTTARPRADESH' then 'Uttar Pradesh'
        else null
      end
  end
  from public.app_users u
  left join public.promoters pr on pr.user_id=u.id
  left join public.states st on st.id=pr.home_state_id
  left join public.org_people op on op.auth_user_id=u.id and op.designation='PROMOTER'
  where u.id=p_user
  limit 1
$state$;
revoke all on function public._weekend_market_rule_state(uuid) from public,anon,authenticated;

create or replace function public._weekend_market_rule_active(p_user uuid)
returns boolean language sql volatile security definer set search_path=public as $active$
  select exists(
    select 1
    from public.prize_weekend_market_settings s
    join public.campaigns c on c.id=s.campaign_id and c.code='RSW-2026'
    join public.app_users u on u.id=p_user and u.role='promoter' and u.is_active
    where s.enabled and s.starts_at is not null
      and now()>=s.starts_at and (s.ends_at is null or now()<s.ends_at)
      and public._weekend_market_rule_state(u.id) is not null
  )
$active$;
revoke all on function public._weekend_market_rule_active(uuid) from public,anon,authenticated;

create or replace function public.get_prize_weekend_market_status(p_campaign uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $status$
declare r jsonb;
begin
  perform public._require_staff();
  select jsonb_build_object(
    'enabled',s.enabled,
    'effective',s.enabled and s.starts_at is not null and now()>=s.starts_at and (s.ends_at is null or now()<s.ends_at),
    'starts_at',s.starts_at,'ends_at',s.ends_at,'speaker_spin_number',8,
    'states',jsonb_build_array('Uttar Pradesh','Maharashtra'),
    -- Retain old response keys for older admin clients during a rolling deploy.
    'markets',jsonb_build_array('Uttar Pradesh','Maharashtra'),
    'state_users',(select count(*) from public.app_users u
      where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is not null),
    'market_users',(select count(*) from public.app_users u
      where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is not null),
    'v8_selected_state_users',(select count(*) from public.app_users u
      join public.prize_v8_users v on v.user_id=u.id and v.enabled
      where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is not null),
    'v8_selected_market_users',(select count(*) from public.app_users u
      join public.prize_v8_users v on v.user_id=u.id and v.enabled
      where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is not null),
    'v8_selected_other_or_unmapped_users',(select count(*) from public.app_users u
      join public.prize_v8_users v on v.user_id=u.id and v.enabled
      where u.role='promoter' and u.is_active and public._weekend_market_rule_state(u.id) is null),
    'speakers_awarded_today',(select count(distinct a.user_id) from public.prize_v8_daily_awards a
      where a.campaign_id=p_campaign and a.biz_date=public.ist_today()
        and public._weekend_market_rule_state(a.user_id) is not null),
    'sunglasses_rule','30% sunglasses / 50% ₹5 snacks / 20% ₹10 snacks when sunglasses stock is available; no-stock fallback 75% / 25%',
    'speaker_rule','Existing Version 8 selected users in Uttar Pradesh or Maharashtra only: one speaker on daily spin 8 when in stock; no catch-up later that day'
  ) into r
  from public.prize_weekend_market_settings s
  where s.campaign_id=p_campaign;
  return r;
end $status$;

create or replace function public.set_prize_weekend_market_enabled(p_campaign uuid,p_enabled boolean)
returns jsonb language plpgsql security definer set search_path=public set lock_timeout='5s' as $toggle$
declare
  u public.app_users;
  s public.prize_weekend_market_settings;
  v_start timestamptz;
  v_end timestamptz;
  v_mh integer;
  v_up integer;
begin
  u:=public._require_staff();
  if u.role<>'admin' then raise exception 'ADMIN_ONLY'; end if;
  if p_enabled is null then raise exception 'Enabled must be true or false'; end if;
  if not exists(select 1 from public.campaigns where id=p_campaign and code='RSW-2026') then
    raise exception 'WEEKEND_RULE_NOT_INSTALLED';
  end if;

  -- Match the draw lock so ending the rule waits for an in-flight eligible draw.
  perform pg_advisory_xact_lock(hashtextextended('rio_weekend_market:'||p_campaign::text,0));
  select * into s from public.prize_weekend_market_settings where campaign_id=p_campaign for update;
  if s.campaign_id is null then raise exception 'WEEKEND_RULE_NOT_INSTALLED'; end if;

  if p_enabled then
    if s.enabled and s.starts_at is not null and now()>=s.starts_at
       and (s.ends_at is null or now()<s.ends_at) then
      return public.get_prize_weekend_market_status(p_campaign);
    end if;

    select count(*) filter (where public._weekend_market_rule_state(u0.id)='Maharashtra'),
           count(*) filter (where public._weekend_market_rule_state(u0.id)='Uttar Pradesh')
      into v_mh,v_up
    from public.app_users u0
    where u0.role='promoter' and u0.is_active;
    if coalesce(v_mh,0)=0 or coalesce(v_up,0)=0 then
      raise exception 'WEEKEND_STATES_NOT_FOUND' using detail=format('Active state user counts: Maharashtra=%s, Uttar Pradesh=%s',coalesce(v_mh,0),coalesce(v_up,0));
    end if;

    v_start:=clock_timestamp();
    update public.prize_weekend_market_settings
      set enabled=true,starts_at=v_start,ends_at=null,updated_at=v_start,updated_by=u.id
      where campaign_id=p_campaign;
    v_end:=null;
  else
    v_end:=clock_timestamp();
    if not s.enabled and s.ends_at is not null then v_end:=s.ends_at; end if;
    update public.prize_weekend_market_settings
      set enabled=false,ends_at=v_end,updated_at=clock_timestamp(),updated_by=u.id
      where campaign_id=p_campaign;
  end if;

  perform public.write_audit('WEEKEND_MARKET_PRIZES_TOGGLED','campaigns',p_campaign::text,
    jsonb_build_object('enabled',p_enabled,
      'starts_at',case when p_enabled then v_start else s.starts_at end,
      'ends_at',v_end,'states',array['UTTAR PRADESH','MAHARASHTRA']));
  return public.get_prize_weekend_market_status(p_campaign);
end $toggle$;
revoke all on function public.get_prize_weekend_market_status(uuid),public.set_prize_weekend_market_enabled(uuid,boolean) from public,anon,authenticated;
grant execute on function public.get_prize_weekend_market_status(uuid),public.set_prize_weekend_market_enabled(uuid,boolean) to authenticated;

-- Start the new scope as soon as this migration is applied. The fixed legacy
-- expiry predicate makes re-running this SQL unable to restart a rule that an
-- administrator has already ended.
do $activate$
declare
  v_campaign uuid;
  v_start timestamptz:=clock_timestamp();
begin
  select id into v_campaign from public.campaigns where code='RSW-2026';
  update public.prize_weekend_market_settings
    set enabled=true,starts_at=v_start,ends_at=null,updated_at=v_start,updated_by=null
    where campaign_id=v_campaign
      and ends_at=make_timestamptz(2026,11,30,0,0,0,'Asia/Kolkata');
  if not found then
    raise exception 'Weekend rule was not in its expected legacy-expired state; no changes committed';
  end if;
end $activate$;

notify pgrst,'reload schema';
commit;
