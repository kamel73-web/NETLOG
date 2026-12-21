create or replace function public.get_ldv_payload(p_mission_id bigint)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_uid    uuid := auth.uid();
  m        public.missions%rowtype;
  o        public.freight_offers%rowtype;
  v_snap   jsonb;
  v_closed boolean;
  v_payload jsonb;
begin
  if v_uid is null then
    raise exception 'Non authentifié' using errcode = '42501';
  end if;

  select * into m from public.missions where id = p_mission_id;
  if not found then
    raise exception 'Mission introuvable' using errcode = 'P0002';
  end if;
  select * into o from public.freight_offers where id = m.offer_id;

  if not (o.donneur_ordre_id is not distinct from v_uid
          or m.transporteur_id is not distinct from v_uid
          or m.chauffeur_id is not distinct from v_uid
          or coalesce(public.is_admin(), false)) then
    raise exception 'Accès refusé' using errcode = '42501';
  end if;

  v_closed := m.livraison_confirmee_at is not null or m.cloturee_at is not null;

  if v_closed then
    select s.payload into v_snap from public.ldv_snapshots s where s.mission_id = m.id;
    if found then
      return v_snap || jsonb_build_object('frozen', true);
    end if;
  end if;

  v_payload := public._build_ldv_payload(m.id);

  if v_closed then
    insert into public.ldv_snapshots (mission_id, payload)
    values (m.id, v_payload) on conflict (mission_id) do nothing;
    v_payload := v_payload || jsonb_build_object('frozen', true);
  end if;
  return v_payload;
end;
$function$;

revoke all on function public._build_ldv_payload(bigint) from public, anon, authenticated;;
