-- Update the reversible temporary V10 mix to 35/20/20/20/5.
begin;
set local lock_timeout='5s';
set local statement_timeout='60s';

do $update_draw$
declare d text; old text; new text;
begin
  select pg_get_functiondef('public._draw_prize_version10(public.campaigns,public.prize_configs,uuid,text)'::regprocedure) into strict d;
  old := $old$when v_temporary and p.code='SNACK5' then 55 when v_temporary and p.code='SNACK10' then 5
        when v_temporary and p.code='SHADES' then 20 when v_temporary and p.code='RIODARE' then 20 when v_temporary and p.code='SPEAKER' then 0$old$;
  new := $new$when v_temporary and p.code='SNACK5' then 35 when v_temporary and p.code='SNACK10' then 20
        when v_temporary and p.code='SHADES' then 20 when v_temporary and p.code='RIODARE' then 20 when v_temporary and p.code='SPEAKER' then 5$new$;
  if position(old in d)=0 then raise exception 'Temporary V10 distribution mapping not recognized'; end if;
  execute replace(d,old,new);
end $update_draw$;

do $update_status$
declare d text; old text; new text;
begin
  select pg_get_functiondef('public.get_prize_v10_status(uuid)'::regprocedure) into strict d;
  old := $old$then jsonb_build_object('SNACK5',55,'SNACK10',5,'SHADES',20,'RIODARE',20,'SPEAKER',0)$old$;
  new := $new$then jsonb_build_object('SNACK5',35,'SNACK10',20,'SHADES',20,'RIODARE',20,'SPEAKER',5)$new$;
  if position(old in d)=0 then raise exception 'Temporary V10 status mapping not recognized'; end if;
  execute replace(d,old,new);
end $update_status$;

update public.prize_v10_allocations
set temporary_target_mix = jsonb_build_object('SNACK5',35,'SNACK10',20,'SHADES',20,'RIODARE',20,'SPEAKER',5)
where campaign_id in (select id from public.campaigns where code='RSW-2026')
  and stock_mask = 31
  and temporary_target_mix <> '{}'::jsonb;

notify pgrst,'reload schema';
commit;
