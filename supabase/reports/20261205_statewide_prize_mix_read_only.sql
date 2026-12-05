-- READ ONLY: verify the Dec 5 regional prize-mix migration after applying it.
-- Run in Supabase SQL Editor. These statements only read database state.

-- 1) Confirm the new allocator, mix marker, toggle state, and preserved window.
select c.code as campaign,
       s.enabled,
       s.starts_at,
       s.ends_at,
       s.enabled and s.starts_at is not null and now() >= s.starts_at
         and (s.ends_at is null or now() < s.ends_at) as rule_effective,
       to_regprocedure('public._draw_prize_weekend_mix_20261205(public.campaigns,public.prize_configs,uuid,text)') is not null as allocator_installed,
       to_regprocedure('public._weekend_mix_group(uuid)') is not null as group_classifier_installed,
       coalesce((select position('mix_version' in p.prosrc)>0 from pg_proc p
         where p.oid=to_regprocedure('public.get_prize_weekend_market_status(uuid)')),false) as status_mix_v2_installed
from public.campaigns c
left join public.prize_weekend_market_settings s on s.campaign_id=c.id
where c.code='RSW-2026';

-- 2) Confirm prize catalogue entries exist and are active.
select code, name, is_active
from public.prizes
where code in ('SHADES','SNACK5','SNACK10','SPEAKER','RIODARE')
order by code;

-- 3) Aggregate cohort classification. Thane/Mumbai card users are the card
-- mix; UP/MH users without cards are the statewide no-card mix. Card-stock
-- users elsewhere remain on the current statewide rule.
select public._weekend_market_rule_state(u.id) as state,
       public._weekend_mix_group(u.id) as mix_group,
       count(*) as active_users
from public.app_users u
where u.role='promoter' and u.is_active
  and public._weekend_market_rule_state(u.id) is not null
group by 1,2
order by 1,2;

-- 4) Count speakers awarded through the new mix today (India business date).
select p.code as prize_code, s.distribution_mode, count(*) as awards
from public.spins s
join public.prizes p on p.id=s.prize_id
where s.campaign_id=(select id from public.campaigns where code='RSW-2026')
  and s.biz_date=public.ist_today()
  and s.distribution_mode like 'weekend_mix_%'
group by p.code,s.distribution_mode
order by s.distribution_mode,p.code;

-- 5) Cumulative outcomes per cohort and stock profile. Percentages are realized
-- shares for each profile, not an assurance about any one user's next spin.
select cohort,stock_mask,total_spins,
       round(100.0*snack5_awarded/nullif(total_spins,0),2) as snack5_pct,
       round(100.0*snack10_awarded/nullif(total_spins,0),2) as snack10_pct,
       round(100.0*shades_awarded/nullif(total_spins,0),2) as shades_pct,
       round(100.0*riodare_awarded/nullif(total_spins,0),2) as riodare_pct,
       round(100.0*speaker_awarded/nullif(total_spins,0),2) as speaker_pct
from public.prize_weekend_mix_allocations
where campaign_id=(select id from public.campaigns where code='RSW-2026')
order by cohort,stock_mask;
