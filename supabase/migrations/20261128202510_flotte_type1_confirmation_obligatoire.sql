create or replace function public.trg_fleet_confirm_first()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if old.is_own_fleet and old.status::text = 'creee'
     and new.status is distinct from old.status
     and new.status::text not in ('acceptee_chauffeur', 'annulee')
     and auth.uid() is not null
     and not coalesce(public.is_admin(), false) then
    raise exception 'Le chauffeur doit d''abord confirmer la réception de cette mission.';
  end if;
  return new;
end $$;
revoke all on function public.trg_fleet_confirm_first() from public, anon, authenticated;

drop trigger if exists trg_fleet_confirm_first on public.missions;
create trigger trg_fleet_confirm_first before update on public.missions
  for each row execute function public.trg_fleet_confirm_first();;
