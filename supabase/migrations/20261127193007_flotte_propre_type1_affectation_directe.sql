alter table public.vehicles
  add column if not exists chauffeur_id uuid references public.profiles(id) on delete set null;
create index if not exists idx_vehicles_chauffeur on public.vehicles(chauffeur_id) where chauffeur_id is not null;

create or replace function public.trg_vehicle_driver_check()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if new.chauffeur_id is null then return new; end if;
  if tg_op = 'UPDATE' and new.chauffeur_id is not distinct from old.chauffeur_id then return new; end if;
  if auth.uid() is null then return new; end if;
  if not exists (
    select 1 from public.profiles d
    where d.id = new.chauffeur_id and d.role::text = 'chauffeur'
      and d.status::text = 'valide' and d.transporteur_id = new.transporteur_id
  ) then
    raise exception 'Ce chauffeur ne fait pas partie de votre flotte.';
  end if;
  return new;
end $$;
revoke all on function public.trg_vehicle_driver_check() from public, anon, authenticated;
drop trigger if exists trg_vehicle_driver_check on public.vehicles;
create trigger trg_vehicle_driver_check before insert or update on public.vehicles
  for each row execute function public.trg_vehicle_driver_check();

alter table public.missions add column if not exists is_own_fleet boolean not null default false;

alter table public.freight_offers drop constraint if exists freight_offers_audience_check;
alter table public.freight_offers add constraint freight_offers_audience_check
  check (audience in ('public', 'own_fleet', 'affiliates', 'own_fleet_and_affiliates', 'fleet_direct'));

create or replace function public.publish_fleet_assignment(p_offer jsonb, p_vehicle_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_user uuid := auth.uid();
  v_allowed boolean := false;
  v_veh public.vehicles;
  v_offer jsonb;
  v_unknown text[];
  v_cols text; v_sel text;
  v_offer_id bigint;
  v_mission_id bigint;
begin
  if v_user is null then
    raise exception 'Authentification requise.' using errcode = '28000';
  end if;
  if jsonb_typeof(p_offer) is distinct from 'object' then
    raise exception 'Données de l''offre invalides.' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.profiles o
    where o.id = v_user and o.role::text in ('donneur_ordre', 'commissionnaire') and o.status::text = 'valide'
  ) then
    raise exception 'Seul un donneur d''ordre actif peut affecter une offre à sa flotte.' using errcode = '42501';
  end if;

  select coalesce(a.autorise, false) into v_allowed from public.my_fleet_access() a limit 1;
  if not coalesce(v_allowed, false) then
    raise exception 'L''option flotte propre n''est pas autorisée pour ce compte.' using errcode = '42501';
  end if;

  select * into v_veh from public.vehicles where id = p_vehicle_id for update;
  if not found or v_veh.transporteur_id <> v_user or v_veh.owner_type <> 'donneur_ordre' then
    raise exception 'Ce véhicule ne fait pas partie de votre flotte.' using errcode = '42501';
  end if;
  if coalesce(v_veh.suspendu_abonnement, false) then
    raise exception 'Ce véhicule est désactivé par votre forfait.' using errcode = '42501';
  end if;
  if not coalesce(v_veh.is_available, true) then
    raise exception 'Ce véhicule n''est pas disponible.' using errcode = '22023';
  end if;
  if v_veh.chauffeur_id is null then
    raise exception 'Aucun chauffeur n''est associé à ce véhicule : associez-lui un chauffeur d''abord.' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.profiles d
    where d.id = v_veh.chauffeur_id and d.role::text = 'chauffeur' and d.status::text = 'valide'
      and d.transporteur_id = v_user
  ) then
    raise exception 'Le chauffeur associé à ce véhicule n''est plus actif.' using errcode = '22023';
  end if;

  select array_agg(k.key) into v_unknown
  from jsonb_object_keys(p_offer) as k(key)
  where k.key <> all (array[
    'donneur_ordre_id','wilaya_depart','commune_depart_id','point_repere_depart','latitude_depart','longitude_depart',
    'wilaya_arrivee','commune_arrivee_id','point_repere_arrivee','latitude_arrivee','longitude_arrivee',
    'description','poids_kg','type_marchandise','prix_propose','payment_method','date_enlevement_souhaitee',
    'type_moyen_exige','nombre_voyages','visibility','audience']);
  if v_unknown is not null then
    raise exception 'Champ(s) d''offre non autorisé(s) : %', array_to_string(v_unknown, ', ') using errcode = '22023';
  end if;

  v_offer := (p_offer - 'donneur_ordre_id' - 'visibility' - 'audience')
    || jsonb_build_object('donneur_ordre_id', v_user, 'visibility', 'restricted', 'audience', 'fleet_direct');

  select string_agg(format('%I', c.attname), ', ' order by c.attnum),
         string_agg(format('offer_row.%I', c.attname), ', ' order by c.attnum)
    into v_cols, v_sel
  from pg_attribute c
  where c.attrelid = 'public.freight_offers'::regclass and c.attnum > 0 and not c.attisdropped
    and c.attname <> 'id' and v_offer ? c.attname;
  if v_cols is null then
    raise exception 'Aucune donnée d''offre reconnue.' using errcode = '22023';
  end if;

  execute format(
    'insert into public.freight_offers (%s) select %s from jsonb_populate_record(null::public.freight_offers, $1) as offer_row returning id',
    v_cols, v_sel) into v_offer_id using v_offer;

  insert into public.missions (offer_id, transporteur_id, vehicle_id, chauffeur_id, status, is_own_fleet)
  values (v_offer_id, v_user, v_veh.id, v_veh.chauffeur_id, 'creee', true)
  returning id into v_mission_id;

  update public.freight_offers
     set transporteur_id = v_user, status = 'attribuee'
   where id = v_offer_id;

  return jsonb_build_object('offer_id', v_offer_id, 'mission_id', v_mission_id);
end $$;
revoke all on function public.publish_fleet_assignment(jsonb, bigint) from public, anon;
grant execute on function public.publish_fleet_assignment(jsonb, bigint) to authenticated;

create or replace function public.confirm_fleet_assignment(p_mission_id bigint)
returns public.missions
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_m public.missions;
begin
  select * into v_m from public.missions where id = p_mission_id for update;
  if not found then raise exception 'Mission introuvable.'; end if;
  if not v_m.is_own_fleet then
    raise exception 'Cette mission n''est pas une affectation de flotte propre.';
  end if;
  if v_m.chauffeur_id is distinct from auth.uid() then
    raise exception 'Seul le chauffeur affecté peut confirmer cette mission.' using errcode = '42501';
  end if;
  if v_m.status <> 'creee' then
    raise exception 'Cette mission est déjà confirmée ou n''est plus à confirmer (statut : %).', v_m.status;
  end if;
  update public.missions set status = 'acceptee_chauffeur' where id = p_mission_id returning * into v_m;
  return v_m;
end $$;
revoke all on function public.confirm_fleet_assignment(bigint) from public, anon;
grant execute on function public.confirm_fleet_assignment(bigint) to authenticated;

create or replace function public.confirm_delivery(p_mission_id bigint, p_reserves text default null::text)
 returns missions
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_mission missions;
  v_offer freight_offers;
  v_caller uuid := auth.uid();
  v_res text := nullif(btrim(regexp_replace(coalesce(p_reserves, ''), '\s+', ' ', 'g')), '');
begin
  select * into v_mission from missions where id = p_mission_id for update;
  if not found then raise exception 'Mission introuvable.'; end if;

  select * into v_offer from freight_offers where id = v_mission.offer_id for update;
  if not found then raise exception 'Offre associée introuvable.'; end if;

  if not (v_offer.donneur_ordre_id = v_caller or is_admin()) then
    raise exception 'Non autorisé à confirmer cette livraison.';
  end if;
  if v_mission.status <> 'livree' then
    raise exception 'Transition invalide depuis le statut: %', v_mission.status;
  end if;

  if v_res is not null then
    if char_length(v_res) > 160 then
      raise exception 'Réserve trop longue (160 caractères maximum, % saisis)', char_length(v_res)
        using errcode = '22001';
    end if;
    insert into mission_reserves (mission_id, phase, auteur_role, auteur_id, texte)
    values (p_mission_id, 'dechargement', 'donneur_ordre', v_caller, v_res)
    on conflict (mission_id, phase, auteur_role)
    do update set texte = excluded.texte, auteur_id = excluded.auteur_id, updated_at = now();
  end if;

  perform set_config('netlog.bypass_status_guard', 'on', true);

  update missions
  set status = 'cloturee', livraison_confirmee_at = now(),
      reserves_livraison = coalesce(v_res, reserves_livraison)
  where id = p_mission_id returning * into v_mission;

  update freight_offers
  set status = 'livree', reserves_livraison = coalesce(v_res, reserves_livraison)
  where id = v_mission.offer_id;

  if not v_mission.is_own_fleet then
    perform record_commission(v_mission.id);
  end if;

  return v_mission;
end;
$function$;

revoke all on function public.confirm_delivery(bigint, text) from public, anon;
grant execute on function public.confirm_delivery(bigint, text) to authenticated, service_role;;
