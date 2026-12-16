-- Correct GST-inclusive unit costs for the Rio Spin & Win campaign.
-- Keep the original spin snapshots in a restricted audit table.
begin;
set local lock_timeout = '10s';

create table if not exists public.rsw_prize_cost_correction_audit (
  spin_id uuid primary key references public.spins(id),
  old_cost numeric(10,2) not null,
  corrected_cost numeric(10,2) not null,
  corrected_at timestamptz not null default now()
);
alter table public.rsw_prize_cost_correction_audit enable row level security;
revoke all on public.rsw_prize_cost_correction_audit from public, anon, authenticated;

do $check$
begin
  if not exists (select 1 from public.campaigns where code='RSW-2026')
     or (select count(*) from public.prizes where code in ('RIODARE','SHADES','SPEAKER')) <> 3 then
    raise exception 'Required campaign or prizes missing';
  end if;
end $check$;

-- The spin guard normally freezes results. Hold its table lock throughout
-- this one-time cost-only correction and restore the guard before commit.
alter table public.spins disable trigger spins_guard;
insert into public.rsw_prize_cost_correction_audit(spin_id,old_cost,corrected_cost)
select s.id,s.prize_cost,v.cost
from public.spins s
join public.campaigns c on c.id=s.campaign_id
join (values ('RIODARE',48.30),('SHADES',56.64),('SPEAKER',295.00)) v(code,cost)
  on v.code=s.prize_code
where c.code='RSW-2026' and s.prize_cost is distinct from v.cost
on conflict (spin_id) do nothing;
update public.spins s set prize_cost=a.corrected_cost
from public.rsw_prize_cost_correction_audit a
where s.id=a.spin_id and s.prize_cost=a.old_cost;
alter table public.spins enable trigger spins_guard;

-- Default prices are shared by the prize catalogue. Active campaign
-- configurations and unused pool slots must also use the corrected costs.
update public.prizes p set default_cost=v.cost,updated_at=now()
from (values ('RIODARE',48.30),('SHADES',56.64),('SPEAKER',295.00)) v(code,cost)
where p.code=v.code and p.default_cost is distinct from v.cost;
update public.prize_config_items i set unit_cost=p.default_cost
from public.prizes p,public.prize_configs pc,public.campaigns c
where i.prize_id=p.id and i.config_id=pc.id and pc.campaign_id=c.id
  and c.code='RSW-2026' and pc.is_active and p.code in ('RIODARE','SHADES','SPEAKER')
  and i.unit_cost is distinct from p.default_cost;
update public.prize_configs pc
set total_cost=x.total_cost,avg_cost=round(x.total_cost/nullif(pc.pool_size,0),4),
    exceeds_target=x.total_cost/nullif(pc.pool_size,0)>pc.target_cost
from (
  select i.config_id,sum(i.quantity*i.unit_cost) as total_cost
  from public.prize_config_items i group by i.config_id
) x,public.campaigns c
where pc.id=x.config_id and pc.campaign_id=c.id and c.code='RSW-2026' and pc.is_active;
update public.prize_pool_slots sl set unit_cost=p.default_cost
from public.prize_pools pp,public.campaigns c,public.prizes p
where sl.pool_id=pp.id and pp.campaign_id=c.id and c.code='RSW-2026'
  and sl.prize_id=p.id and sl.used_at is null and pp.exhausted_at is null
  and pp.voided_at is null and p.code in ('RIODARE','SHADES','SPEAKER')
  and sl.unit_cost is distinct from p.default_cost;
commit;
