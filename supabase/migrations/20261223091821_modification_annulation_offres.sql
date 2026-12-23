-- Règles de modification et d'annulation d'une offre
begin;

alter table public.freight_offers
  add column if not exists annulation_motif text,
  add column if not exists annulee_at timestamptz,
  add column if not exists annulee_par uuid;
alter table public.proposals add column if not exists cloture_motif text;

-- Un transporteur peut reproposer après une modification de l'offre
alter table public.proposals drop constraint if exists proposals_offer_id_transporteur_id_key;
drop index if exists public.proposals_offer_id_transporteur_id_key;
create unique index if not exists proposals_une_active_par_transporteur
  on public.proposals (offer_id, transporteur_id)
  where cloture_motif is distinct from 'offre_modifiee';

create table if not exists public.offer_events (
  id bigint generated always as identity primary key,
  offer_id bigint not null references public.freight_offers(id) on delete cascade,
  actor_id uuid,
  type text not null check (type in ('modification', 'annulation')),
  motif text,
  avant jsonb,
  apres jsonb,
  created_at timestamptz not null default now()
);
create table if not exists public.offer_notifications (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  offer_id bigint not null references public.freight_offers(id) on delete cascade,
  message text not null,
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index if not exists offer_notifications_non_lues
  on public.offer_notifications (user_id) where read_at is null;

alter table public.offer_events enable row level security;
alter table public.offer_notifications enable row level security;
revoke all on public.offer_events, public.offer_notifications from anon, authenticated;
grant select on public.offer_events, public.offer_notifications to authenticated;
drop policy if exists offer_events_select on public.offer_events;
create policy offer_events_select on public.offer_events for select to authenticated
  using (public.is_admin() or exists (select 1 from public.freight_offers o
         where o.id = offer_id and o.donneur_ordre_id = auth.uid()));
drop policy if exists offer_notifications_select on public.offer_notifications;
create policy offer_notifications_select on public.offer_notifications for select to authenticated
  using (user_id = auth.uid());

create or replace function public.mark_offer_notifications_read(p_ids bigint[])
returns void language sql security definer set search_path = public as $$
  update offer_notifications set read_at = now()
  where id = any(p_ids) and user_id = auth.uid() and read_at is null;
$$;

create or replace function public.update_freight_offer(p_offer_id bigint, p_changes jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_old freight_offers;
  v_new freight_offers;
  v_bad text;
  v_count int := 0;
begin
  select * into v_old from freight_offers where id = p_offer_id for update;
  if not found then raise exception 'Offre introuvable.'; end if;
  if auth.uid() is null or not (v_old.donneur_ordre_id = auth.uid() or coalesce(is_admin(), false)) then
    raise exception 'Accès refusé.' using errcode = '42501';
  end if;
  if v_old.status <> 'ouverte' or exists (select 1 from missions where offer_id = p_offer_id) then
    raise exception 'Cette offre est attribuée ou close : elle n''est plus modifiable.';
  end if;

  select string_agg(k, ', ') into v_bad from jsonb_object_keys(p_changes) k
  where k <> all (array['wilaya_depart','point_repere_depart','wilaya_arrivee','point_repere_arrivee',
    'description','poids_kg','type_marchandise','prix_propose','date_enlevement_souhaitee',
    'type_moyen_exige','nombre_voyages']);
  if v_bad is not null then raise exception 'Champ(s) non modifiable(s) : %', v_bad; end if;

  v_new := jsonb_populate_record(v_old, p_changes);
  if to_jsonb(v_new) = to_jsonb(v_old) then
    return jsonb_build_object('changed', false, 'propositions_annulees', 0);
  end if;
  if coalesce(v_new.poids_kg, 1) <= 0 or coalesce(v_new.prix_propose, 0) < 0
     or coalesce(v_new.nombre_voyages, 1) < 1 then
    raise exception 'Poids, prix ou nombre de voyages invalide.';
  end if;

  update freight_offers set
    wilaya_depart = v_new.wilaya_depart,
    wilaya_arrivee = v_new.wilaya_arrivee,
    -- la commune et le GPS n'ont plus de sens si la wilaya change
    commune_depart_id = case when v_new.wilaya_depart = v_old.wilaya_depart then commune_depart_id end,
    latitude_depart = case when v_new.wilaya_depart = v_old.wilaya_depart then latitude_depart end,
    longitude_depart = case when v_new.wilaya_depart = v_old.wilaya_depart then longitude_depart end,
    commune_arrivee_id = case when v_new.wilaya_arrivee = v_old.wilaya_arrivee then commune_arrivee_id end,
    latitude_arrivee = case when v_new.wilaya_arrivee = v_old.wilaya_arrivee then latitude_arrivee end,
    longitude_arrivee = case when v_new.wilaya_arrivee = v_old.wilaya_arrivee then longitude_arrivee end,
    point_repere_depart = v_new.point_repere_depart,
    point_repere_arrivee = v_new.point_repere_arrivee,
    description = v_new.description,
    poids_kg = v_new.poids_kg,
    type_marchandise = v_new.type_marchandise,
    prix_propose = v_new.prix_propose,
    date_enlevement_souhaitee = v_new.date_enlevement_souhaitee,
    type_moyen_exige = v_new.type_moyen_exige,
    nombre_voyages = v_new.nombre_voyages
  where id = p_offer_id;

  insert into offer_events (offer_id, actor_id, type, avant, apres)
  values (p_offer_id, auth.uid(), 'modification', to_jsonb(v_old), p_changes);

  with closed as (
    update proposals set status = 'refusee', cloture_motif = 'offre_modifiee'
    where offer_id = p_offer_id and status = 'en_attente'
    returning transporteur_id
  ), notified as (
    insert into offer_notifications (user_id, offer_id, message)
    select transporteur_id, p_offer_id,
      format('L''offre n° %s a été modifiée : votre proposition est annulée. Vous pouvez en envoyer une nouvelle.', p_offer_id)
    from closed where transporteur_id is not null
    returning 1
  )
  select count(*) into v_count from notified;

  return jsonb_build_object('changed', true, 'propositions_annulees', v_count);
end $$;

create or replace function public.cancel_freight_offer(p_offer_id bigint, p_motif text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_offer freight_offers;
  v_motif text := nullif(btrim(coalesce(p_motif, '')), '');
  v_attribuee boolean;
  v_users uuid[];
begin
  select * into v_offer from freight_offers where id = p_offer_id for update;
  if not found then raise exception 'Offre introuvable.'; end if;
  if auth.uid() is null or not (v_offer.donneur_ordre_id = auth.uid() or coalesce(is_admin(), false)) then
    raise exception 'Accès refusé.' using errcode = '42501';
  end if;
  if v_offer.status = 'annulee' then raise exception 'Cette offre est déjà annulée.'; end if;

  perform 1 from missions where offer_id = p_offer_id for update;
  if v_offer.status not in ('ouverte', 'attribuee') or exists (
       select 1 from missions where offer_id = p_offer_id
       and (chargement_at is not null or status::text not in
            ('creee', 'acceptee_chauffeur', 'en_route_chargement', 'sur_site_chargement', 'annulee'))) then
    raise exception 'La marchandise est chargée ou livrée : annulation impossible.';
  end if;
  v_attribuee := v_offer.status = 'attribuee' or exists (select 1 from missions where offer_id = p_offer_id);
  if v_attribuee and coalesce(length(v_motif), 0) < 10 then
    raise exception 'Offre attribuée : un motif d''au moins 10 caractères est obligatoire.';
  end if;

  select array_agg(distinct u) into v_users from (
    select transporteur_id u from proposals where offer_id = p_offer_id and status in ('en_attente', 'acceptee')
    union select transporteur_id from missions where offer_id = p_offer_id
    union select chauffeur_id from missions where offer_id = p_offer_id
  ) s where u is not null and u <> v_offer.donneur_ordre_id;

  update proposals set status = 'refusee', cloture_motif = 'offre_annulee'
  where offer_id = p_offer_id and status = 'en_attente';
  -- libère aussi la réservation du portefeuille (trigger existant)
  update missions set status = 'annulee' where offer_id = p_offer_id and status::text <> 'annulee';
  update freight_offers set status = 'annulee', annulation_motif = v_motif,
         annulee_at = now(), annulee_par = auth.uid()
  where id = p_offer_id;

  insert into offer_events (offer_id, actor_id, type, motif, avant)
  values (p_offer_id, auth.uid(), 'annulation', v_motif, to_jsonb(v_offer));
  insert into offer_notifications (user_id, offer_id, message)
  select u, p_offer_id,
    format('L''offre n° %s a été annulée.', p_offer_id) || coalesce(' Motif : ' || v_motif, '')
  from unnest(v_users) u
  where exists (select 1 from profiles p where p.id = u);

  return jsonb_build_object('cancelled', true);
end $$;

revoke all on function public.update_freight_offer(bigint, jsonb),
  public.cancel_freight_offer(bigint, text), public.mark_offer_notifications_read(bigint[]) from public, anon;
grant execute on function public.update_freight_offer(bigint, jsonb),
  public.cancel_freight_offer(bigint, text), public.mark_offer_notifications_read(bigint[]) to authenticated;

-- Interdit de contourner les règles par une écriture directe depuis le navigateur.
-- (Non « security definer » : dans les fonctions ci-dessus, current_user n'est pas 'authenticated'.)
create or replace function public.guard_offer_direct_write()
returns trigger language plpgsql set search_path = public as $$
declare
  cols text[] := array['status','wilaya_depart','wilaya_arrivee','point_repere_depart','point_repere_arrivee',
    'description','poids_kg','type_marchandise','prix_propose','date_enlevement_souhaitee',
    'type_moyen_exige','nombre_voyages','annulation_motif','annulee_at','annulee_par'];
  c text;
begin
  if current_user in ('authenticated', 'anon') and not coalesce(is_admin(), false) then
    foreach c in array cols loop
      if (to_jsonb(new) -> c) is distinct from (to_jsonb(old) -> c) then
        raise exception 'Modification directe interdite (%). Utilisez Modifier ou Annuler.', c using errcode = '42501';
      end if;
    end loop;
  end if;
  return new;
end $$;
drop trigger if exists trg_guard_offer_direct_write on public.freight_offers;
create trigger trg_guard_offer_direct_write before update on public.freight_offers
  for each row execute function public.guard_offer_direct_write();

create or replace function public.guard_mission_direct_cancel()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.status::text = 'annulee' and old.status::text <> 'annulee'
     and current_user in ('authenticated', 'anon') and not coalesce(is_admin(), false) then
    raise exception 'Annulation directe interdite : elle passe par l''annulation de l''offre, avec un motif.'
      using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists trg_guard_mission_direct_cancel on public.missions;
create trigger trg_guard_mission_direct_cancel before update of status on public.missions
  for each row execute function public.guard_mission_direct_cancel();

commit;
