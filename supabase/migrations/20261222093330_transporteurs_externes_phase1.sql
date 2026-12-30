-- Phase 1 : transporteurs affiliés NON abonnés (fiches externes + liens d'invitation sécurisés).
-- Aucun compte Auth, aucun profil NETLOG : tables dédiées, identifiants distincts des UUID de profils.
-- Le jeton du lien n'est JAMAIS stocké : seule son empreinte SHA-256 l'est. Le jeton se recalcule (HMAC) à partir
-- d'une clé gardée dans Vault, ce qui permet de recopier le lien tant qu'il est valide.

do $$
begin
  if not exists (select 1 from vault.secrets where name = 'external_invitation_key') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'),
      'external_invitation_key', 'Clé de dérivation des jetons d''invitation des transporteurs externes');
  end if;
end $$;

create table if not exists public.external_carriers (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  nom text not null check (char_length(btrim(nom)) between 2 and 150),
  telephone text,
  email text,
  wilaya_code smallint references public.wilayas(code),
  contact_nom text check (contact_nom is null or char_length(contact_nom) <= 100),
  observations text check (observations is null or char_length(observations) <= 500),
  statut text not null default 'actif' check (statut in ('actif', 'retire')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  retire_at timestamptz,
  constraint external_carriers_contact_check check (telephone is not null or email is not null)
);
create unique index if not exists external_carriers_owner_tel_uq
  on public.external_carriers (owner_id, telephone) where telephone is not null and statut = 'actif';
create unique index if not exists external_carriers_owner_email_uq
  on public.external_carriers (owner_id, email) where email is not null and statut = 'actif';
create index if not exists external_carriers_owner_idx on public.external_carriers (owner_id, statut);

create table if not exists public.external_carrier_invitations (
  id uuid primary key default gen_random_uuid(),
  external_carrier_id uuid not null references public.external_carriers(id) on delete cascade,
  token_hash bytea not null unique,
  statut text not null default 'active' check (statut in ('active', 'revoked', 'replaced')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  revoked_at timestamptz,
  last_used_at timestamptz,
  use_count integer not null default 0
);
create unique index if not exists external_invitations_one_active_uq
  on public.external_carrier_invitations (external_carrier_id) where statut = 'active';

create table if not exists public.external_carrier_events (
  id bigint generated always as identity primary key,
  owner_id uuid not null references public.profiles(id) on delete cascade,
  external_carrier_id uuid references public.external_carriers(id) on delete set null,
  event text not null,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists external_events_owner_idx on public.external_carrier_events (owner_id, event, created_at);

-- Aucun accès direct : tout passe par les fonctions ci-dessous
alter table public.external_carriers enable row level security;
alter table public.external_carrier_invitations enable row level security;
alter table public.external_carrier_events enable row level security;
revoke all on table public.external_carriers, public.external_carrier_invitations, public.external_carrier_events from anon, authenticated;

-- ===== Fonctions internes (schéma private, non appelables par les clients) =====
create or replace function private.normalize_dz_phone(p text)
returns text language plpgsql immutable set search_path = pg_catalog as $$
declare s text;
begin
  if p is null then return null; end if;
  s := regexp_replace(p, '[\s\.\-\(\)]', '', 'g');
  if s ~ '^\+213' then s := '0' || substr(s, 5);
  elsif s ~ '^00213' then s := '0' || substr(s, 6);
  elsif s ~ '^213[0-9]{9}$' then s := '0' || substr(s, 4);
  end if;
  if s !~ '^0[1-9][0-9]{7,8}$' then return null; end if;
  return s;
end $$;

create or replace function private.ext_token(p_inv uuid)
returns text language plpgsql security definer set search_path = pg_catalog, public, extensions, vault as $$
declare v_key text;
begin
  select decrypted_secret into v_key from vault.decrypted_secrets where name = 'external_invitation_key';
  if v_key is null then raise exception 'Clé des liens d''invitation manquante.'; end if;
  return translate(rtrim(encode(extensions.hmac(p_inv::text, v_key, 'sha256'), 'base64'), '='), '+/', '-_');
end $$;

create or replace function private.ext_log(p_owner uuid, p_carrier uuid, p_event text, p_detail jsonb default '{}'::jsonb)
returns void language sql security definer set search_path = pg_catalog, public as $$
  insert into public.external_carrier_events (owner_id, external_carrier_id, event, detail)
  values (p_owner, p_carrier, p_event, coalesce(p_detail, '{}'::jsonb));
$$;

create or replace function private.ext_new_invitation(p_carrier uuid, p_days integer)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, extensions as $$
declare v_id uuid := gen_random_uuid(); v_token text; v_exp timestamptz := now() + make_interval(days => p_days);
begin
  v_token := private.ext_token(v_id);
  insert into public.external_carrier_invitations (id, external_carrier_id, token_hash, expires_at)
  values (v_id, p_carrier, extensions.digest(v_token, 'sha256'), v_exp);
  return jsonb_build_object('invitation_id', v_id, 'token', v_token, 'expires_at', v_exp);
end $$;

create or replace function private.ext_prepare(
  p_owner uuid, p_nom text, p_tel text, p_email text, p_wilaya integer, p_contact text, p_obs text, p_exclude uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public as $$
declare
  v_nom text := btrim(coalesce(p_nom, ''));
  v_tel text; v_email text;
  v_contact text := nullif(btrim(coalesce(p_contact, '')), '');
  v_obs text := nullif(btrim(coalesce(p_obs, '')), '');
begin
  if char_length(v_nom) < 2 or char_length(v_nom) > 150 then
    raise exception 'Le nom ou la raison sociale est obligatoire (2 à 150 caractères).';
  end if;
  if nullif(btrim(coalesce(p_tel, '')), '') is not null then
    v_tel := private.normalize_dz_phone(p_tel);
    if v_tel is null then
      raise exception 'Numéro de téléphone invalide (format algérien attendu, par exemple 0550 12 34 56).';
    end if;
  end if;
  if nullif(btrim(coalesce(p_email, '')), '') is not null then
    v_email := lower(btrim(p_email));
    if char_length(v_email) > 254 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      raise exception 'Adresse e-mail invalide.';
    end if;
  end if;
  if v_tel is null and v_email is null then
    raise exception 'Renseignez au moins un numéro de téléphone ou une adresse e-mail.';
  end if;
  if p_wilaya is not null and not exists (select 1 from public.wilayas where code = p_wilaya) then
    raise exception 'Wilaya inconnue.';
  end if;
  if v_contact is not null and char_length(v_contact) > 100 then
    raise exception 'Nom du contact trop long (100 caractères maximum).';
  end if;
  if v_obs is not null and char_length(v_obs) > 500 then
    raise exception 'Observations trop longues (500 caractères maximum).';
  end if;
  if exists (select 1 from public.external_carriers e
              where e.owner_id = p_owner and e.statut = 'actif' and (p_exclude is null or e.id <> p_exclude)
                and ((v_tel is not null and e.telephone = v_tel) or (v_email is not null and e.email = v_email))) then
    raise exception 'Un transporteur avec ce téléphone ou cette adresse e-mail est déjà dans votre liste.';
  end if;
  if exists (select 1 from public.profiles pr
              where pr.role::text = 'transporteur'
                and ((v_tel is not null and private.normalize_dz_phone(pr.phone) = v_tel)
                  or (v_email is not null and lower(pr.email) = v_email))) then
    raise exception 'Un transporteur inscrit à NETLOG utilise déjà ces coordonnées : recherchez-le dans « Transporteur inscrit » pour lui envoyer une demande d''affiliation.';
  end if;
  return jsonb_build_object('nom', v_nom, 'telephone', v_tel, 'email', v_email,
                            'wilaya', p_wilaya, 'contact', v_contact, 'obs', v_obs);
end $$;

revoke all on function private.normalize_dz_phone(text) from public, anon, authenticated;
revoke all on function private.ext_token(uuid) from public, anon, authenticated;
revoke all on function private.ext_log(uuid, uuid, text, jsonb) from public, anon, authenticated;
revoke all on function private.ext_new_invitation(uuid, integer) from public, anon, authenticated;
revoke all on function private.ext_prepare(uuid, text, text, text, integer, text, text, uuid) from public, anon, authenticated;

-- ===== Quotas : les transporteurs externes comptent comme des affiliés =====
create or replace function public.my_affiliate_quota()
 returns table(autorise boolean, limite integer, utilises bigint)
 language sql stable security definer set search_path to 'public'
as $function$
  select can_use_affiliated_carriers(auth.uid()), affiliate_limit(auth.uid()),
         (select count(*) from directory_members m join private_directories d on d.id = m.directory_id
           where d.owner_id = auth.uid() and m.vehicle_id is null and m.chauffeur_id is null
             and m.status in ('en_attente', 'accepte'))
         + (select count(*) from external_carriers e where e.owner_id = auth.uid() and e.statut = 'actif');
$function$;

create or replace function public.invite_carrier(p_carrier uuid)
 returns directory_members
 language plpgsql security definer set search_path to 'public'
as $function$
declare v_dir bigint; v_row directory_members; v_exists boolean; v_limit int; v_count int;
begin
  if not can_use_affiliated_carriers(auth.uid()) then
    raise exception 'Votre forfait ne permet pas d''affilier des transporteurs.';
  end if;
  if p_carrier is null or p_carrier = auth.uid() or not exists (
       select 1 from profiles where id = p_carrier and role = 'transporteur' and status = 'valide' and coalesce(is_active, true)) then
    raise exception 'Transporteur introuvable ou non validé.';
  end if;
  v_dir := ensure_my_directory();
  select * into v_row from directory_members
   where directory_id = v_dir and transporteur_id = p_carrier and vehicle_id is null and chauffeur_id is null for update;
  v_exists := found;
  if v_exists and v_row.status in ('en_attente', 'accepte') then
    raise exception 'Ce transporteur est déjà dans votre liste (statut : %).', v_row.status;
  end if;
  v_limit := affiliate_limit(auth.uid());
  select count(*) into v_count from directory_members
   where directory_id = v_dir and vehicle_id is null and chauffeur_id is null and status in ('en_attente', 'accepte');
  v_count := v_count + (select count(*) from external_carriers where owner_id = auth.uid() and statut = 'actif');
  if v_count >= v_limit then
    raise exception 'Limite de transporteurs affiliés atteinte pour votre forfait (% transporteur(s)).', v_limit;
  end if;
  if v_exists then
    update directory_members set status = 'en_attente', invited_by = auth.uid() where id = v_row.id returning * into v_row;
  else
    insert into directory_members (directory_id, transporteur_id, status, invited_by)
    values (v_dir, p_carrier, 'en_attente', auth.uid()) returning * into v_row;
  end if;
  return v_row;
end;
$function$;

-- ===== Fonctions publiques (réservées aux utilisateurs connectés) =====
create or replace function public.create_external_carrier(
  p_nom text, p_telephone text default null, p_email text default null,
  p_wilaya integer default null, p_contact text default null, p_observations text default null)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public as $$
declare
  v_uid uuid := auth.uid(); v_p jsonb; v_limit int; v_count int; v_id uuid; v_inv jsonb; v_recent int;
begin
  if v_uid is null then raise exception 'Connexion requise.'; end if;
  perform 1 from public.profiles where id = v_uid for update;
  if not exists (select 1 from public.profiles where id = v_uid
                  and role::text in ('donneur_ordre', 'commissionnaire') and status::text = 'valide') then
    raise exception 'Seul un donneur d''ordre actif peut enregistrer un transporteur externe.';
  end if;
  if not public.can_use_affiliated_carriers(v_uid) then
    raise exception 'Votre forfait ne permet pas d''affilier des transporteurs.';
  end if;
  select count(*) into v_recent from public.external_carrier_events
   where owner_id = v_uid and event = 'creation' and created_at > now() - interval '24 hours';
  if v_recent >= 30 then raise exception 'Trop de créations en 24 heures : réessayez demain.'; end if;

  v_p := private.ext_prepare(v_uid, p_nom, p_telephone, p_email, p_wilaya, p_contact, p_observations, null);

  v_limit := public.affiliate_limit(v_uid);
  select (select count(*) from public.directory_members m join public.private_directories d on d.id = m.directory_id
           where d.owner_id = v_uid and m.vehicle_id is null and m.chauffeur_id is null and m.status in ('en_attente', 'accepte'))
       + (select count(*) from public.external_carriers e where e.owner_id = v_uid and e.statut = 'actif')
    into v_count;
  if v_count >= v_limit then
    raise exception 'Limite de transporteurs affiliés atteinte pour votre forfait (% transporteur(s)).', v_limit;
  end if;

  insert into public.external_carriers (owner_id, nom, telephone, email, wilaya_code, contact_nom, observations)
  values (v_uid, v_p->>'nom', v_p->>'telephone', v_p->>'email', (v_p->>'wilaya')::smallint, v_p->>'contact', v_p->>'obs')
  returning id into v_id;

  v_inv := private.ext_new_invitation(v_id, 30);
  perform private.ext_log(v_uid, v_id, 'creation', jsonb_build_object('nom', v_p->>'nom'));
  perform private.ext_log(v_uid, v_id, 'invitation_creee', jsonb_build_object('expires_at', v_inv->>'expires_at'));
  return jsonb_build_object('id', v_id, 'token', v_inv->>'token', 'expires_at', v_inv->>'expires_at');
end $$;

create or replace function public.update_external_carrier(
  p_carrier_id uuid, p_nom text, p_telephone text default null, p_email text default null,
  p_wilaya integer default null, p_contact text default null, p_observations text default null)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
declare v_uid uuid := auth.uid(); v_p jsonb;
begin
  if v_uid is null then raise exception 'Connexion requise.'; end if;
  if not exists (select 1 from public.external_carriers where id = p_carrier_id and owner_id = v_uid and statut = 'actif') then
    raise exception 'Transporteur introuvable.';
  end if;
  v_p := private.ext_prepare(v_uid, p_nom, p_telephone, p_email, p_wilaya, p_contact, p_observations, p_carrier_id);
  update public.external_carriers
     set nom = v_p->>'nom', telephone = v_p->>'telephone', email = v_p->>'email',
         wilaya_code = (v_p->>'wilaya')::smallint, contact_nom = v_p->>'contact', observations = v_p->>'obs',
         updated_at = now()
   where id = p_carrier_id;
  perform private.ext_log(v_uid, p_carrier_id, 'modification');
end $$;

create or replace function public.get_external_invitation(p_carrier_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public as $$
declare v_uid uuid := auth.uid(); v_inv public.external_carrier_invitations;
begin
  if v_uid is null then raise exception 'Connexion requise.'; end if;
  if not exists (select 1 from public.external_carriers where id = p_carrier_id and owner_id = v_uid and statut = 'actif') then
    raise exception 'Transporteur introuvable.';
  end if;
  select * into v_inv from public.external_carrier_invitations
   where external_carrier_id = p_carrier_id and statut = 'active';
  if not found then return jsonb_build_object('statut', 'aucune'); end if;
  if v_inv.expires_at <= now() then
    return jsonb_build_object('statut', 'expiree', 'expires_at', v_inv.expires_at, 'created_at', v_inv.created_at);
  end if;
  return jsonb_build_object('statut', 'active', 'token', private.ext_token(v_inv.id),
                            'expires_at', v_inv.expires_at, 'created_at', v_inv.created_at);
end $$;

create or replace function public.renew_external_invitation(p_carrier_id uuid, p_days integer default 30)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public as $$
declare v_uid uuid := auth.uid(); v_inv jsonb;
begin
  if v_uid is null then raise exception 'Connexion requise.'; end if;
  if p_days is null or p_days < 1 or p_days > 90 then raise exception 'Durée de validité invalide (1 à 90 jours).'; end if;
  if not exists (select 1 from public.external_carriers where id = p_carrier_id and owner_id = v_uid and statut = 'actif') then
    raise exception 'Transporteur introuvable.';
  end if;
  update public.external_carrier_invitations
     set statut = 'replaced', revoked_at = now()
   where external_carrier_id = p_carrier_id and statut = 'active';
  v_inv := private.ext_new_invitation(p_carrier_id, p_days);
  perform private.ext_log(v_uid, p_carrier_id, 'invitation_renouvelee', jsonb_build_object('expires_at', v_inv->>'expires_at'));
  return jsonb_build_object('token', v_inv->>'token', 'expires_at', v_inv->>'expires_at');
end $$;

create or replace function public.revoke_external_invitation(p_carrier_id uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
declare v_uid uuid := auth.uid(); v_n int;
begin
  if v_uid is null then raise exception 'Connexion requise.'; end if;
  if not exists (select 1 from public.external_carriers where id = p_carrier_id and owner_id = v_uid and statut = 'actif') then
    raise exception 'Transporteur introuvable.';
  end if;
  update public.external_carrier_invitations
     set statut = 'revoked', revoked_at = now()
   where external_carrier_id = p_carrier_id and statut = 'active';
  get diagnostics v_n = row_count;
  if v_n = 0 then raise exception 'Aucune invitation active à révoquer.'; end if;
  perform private.ext_log(v_uid, p_carrier_id, 'invitation_revoquee');
end $$;

-- Retrait d'un transporteur externe. Phase 2/3 : bloquer le retrait tant qu'il a des prestations en cours.
create or replace function public.remove_external_carrier(p_carrier_id uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Connexion requise.'; end if;
  if not exists (select 1 from public.external_carriers where id = p_carrier_id and owner_id = v_uid and statut = 'actif') then
    raise exception 'Transporteur introuvable.';
  end if;
  update public.external_carrier_invitations
     set statut = 'revoked', revoked_at = now()
   where external_carrier_id = p_carrier_id and statut = 'active';
  update public.external_carriers set statut = 'retire', retire_at = now(), updated_at = now() where id = p_carrier_id;
  perform private.ext_log(v_uid, p_carrier_id, 'retrait');
end $$;

create or replace function public.list_my_external_carriers()
returns table(
  id uuid, nom text, telephone text, email text, wilaya_code smallint, wilaya text, contact_nom text,
  observations text, created_at timestamptz, invitation_statut text, invitation_created_at timestamptz,
  invitation_expires_at timestamptz, nb_propositions integer, nb_acceptees integer, nb_en_cours integer, nb_terminees integer)
language sql stable security definer set search_path = pg_catalog, public as $$
  select e.id, e.nom, e.telephone, e.email, e.wilaya_code, w.name, e.contact_nom, e.observations, e.created_at,
         case when i.id is null then 'aucune'
              when i.expires_at <= now() then 'expiree'
              else 'active' end,
         i.created_at, i.expires_at, 0, 0, 0, 0
    from public.external_carriers e
    left join public.wilayas w on w.code = e.wilaya_code
    left join public.external_carrier_invitations i on i.external_carrier_id = e.id and i.statut = 'active'
   where e.owner_id = auth.uid() and e.statut = 'actif'
   order by e.created_at desc;
$$;

revoke all on function public.create_external_carrier(text, text, text, integer, text, text) from public, anon;
revoke all on function public.update_external_carrier(uuid, text, text, text, integer, text, text) from public, anon;
revoke all on function public.get_external_invitation(uuid) from public, anon;
revoke all on function public.renew_external_invitation(uuid, integer) from public, anon;
revoke all on function public.revoke_external_invitation(uuid) from public, anon;
revoke all on function public.remove_external_carrier(uuid) from public, anon;
revoke all on function public.list_my_external_carriers() from public, anon;
grant execute on function public.create_external_carrier(text, text, text, integer, text, text) to authenticated, service_role;
grant execute on function public.update_external_carrier(uuid, text, text, text, integer, text, text) to authenticated, service_role;
grant execute on function public.get_external_invitation(uuid) to authenticated, service_role;
grant execute on function public.renew_external_invitation(uuid, integer) to authenticated, service_role;
grant execute on function public.revoke_external_invitation(uuid) to authenticated, service_role;
grant execute on function public.remove_external_carrier(uuid) to authenticated, service_role;
grant execute on function public.list_my_external_carriers() to authenticated, service_role;
