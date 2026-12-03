-- 20261127_controle_facture_paiement.sql
-- Contrôle des factures par le donneur d'ordre (mission par mission) et circuit de paiement :
--   le donneur d'ordre DÉCLARE le paiement de la facture entière, le transporteur abonné le CONFIRME ou le CONTESTE.
-- Un écart sur une mission bloque le paiement : le transporteur annule la facture et la réémet.
-- Pas de paiement partiel. Idempotent. À appliquer D'ABORD sur le STAGING.
-- Le statut « payee » de la facture reste le statut final ; « paiement déclaré » = colonnes paiement_declare_*.

begin;

-- 1) Contrôle par ligne (une ligne = une mission facturée)
alter table public.invoice_lines
  add column if not exists controle text not null default 'a_controler',
  add column if not exists controle_note text,
  add column if not exists controle_par uuid references public.profiles(id),
  add column if not exists controle_at timestamptz;

alter table public.invoice_lines drop constraint if exists invoice_lines_controle_check;
alter table public.invoice_lines add constraint invoice_lines_controle_check
  check (controle in ('a_controler', 'conforme', 'ecart'));
alter table public.invoice_lines drop constraint if exists invoice_lines_ecart_note_check;
alter table public.invoice_lines add constraint invoice_lines_ecart_note_check
  check (controle <> 'ecart' or char_length(btrim(coalesce(controle_note, ''))) >= 3);

-- 2) Contrôle global et paiement déclaré, au niveau de la facture
alter table public.invoices
  add column if not exists controle_statut text not null default 'a_controler',
  add column if not exists paiement_declare_at timestamptz,
  add column if not exists paiement_declare_par uuid references public.profiles(id),
  add column if not exists paiement_declare_date date,
  add column if not exists paiement_declare_mode text,
  add column if not exists paiement_declare_reference text,
  add column if not exists paiement_conteste_at timestamptz,
  add column if not exists paiement_conteste_motif text,
  add column if not exists paiement_confirme_at timestamptz;

alter table public.invoices drop constraint if exists invoices_controle_statut_check;
alter table public.invoices add constraint invoices_controle_statut_check
  check (controle_statut in ('a_controler', 'conforme', 'ecart'));
alter table public.invoices drop constraint if exists invoices_paiement_declare_mode_check;
alter table public.invoices add constraint invoices_paiement_declare_mode_check
  check (paiement_declare_mode is null or paiement_declare_mode in ('especes', 'cheque', 'virement', 'traite'));

-- 3) Recalcul du contrôle global (interne, non appelable par les clients)
create or replace function public._refresh_invoice_controle(p_invoice_id bigint)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_ecart int; v_total int; v_conf int;
begin
  select count(*) filter (where controle = 'ecart'),
         count(*),
         count(*) filter (where controle = 'conforme')
    into v_ecart, v_total, v_conf
    from public.invoice_lines where invoice_id = p_invoice_id and active;
  update public.invoices
     set controle_statut = case when v_ecart > 0 then 'ecart'
                                when v_total > 0 and v_conf = v_total then 'conforme'
                                else 'a_controler' end
   where id = p_invoice_id;
end;
$$;
revoke all on function public._refresh_invoice_controle(bigint) from public, anon, authenticated;

-- 4) Vue de contrôle : facture + missions facturées + réserves (donneur d'ordre, transporteur, administrateur)
create or replace function public.invoice_control_view(p_invoice_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_inv public.invoices;
begin
  if auth.uid() is null then raise exception 'Connexion requise.'; end if;
  select * into v_inv from public.invoices where id = p_invoice_id;
  if not found or not (v_inv.donneur_ordre_id = auth.uid() or v_inv.transporteur_id = auth.uid() or public.is_admin()) then
    raise exception 'Facture introuvable.';
  end if;
  return jsonb_build_object(
    'invoice', to_jsonb(v_inv),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'line_id', l.id, 'mission_id', l.mission_id, 'offer_id', l.offer_id,
        'designation', l.designation, 'date_prestation', l.date_prestation, 'montant_ht', l.montant_ht,
        'controle', l.controle, 'controle_note', l.controle_note, 'controle_at', l.controle_at,
        'mission_status', m.status, 'livraison_confirmee_at', m.livraison_confirmee_at,
        'reserves', coalesce((
          select jsonb_agg(jsonb_build_object('phase', r.phase, 'auteur_role', r.auteur_role, 'texte', r.texte) order by r.id)
            from public.mission_reserves r where r.mission_id = l.mission_id), '[]'::jsonb)
      ) order by l.id)
      from public.invoice_lines l
      join public.missions m on m.id = l.mission_id
      where l.invoice_id = p_invoice_id and l.active), '[]'::jsonb));
end;
$$;

-- 5) Le donneur d'ordre contrôle les missions de la facture : conforme ou écart (motif obligatoire)
create or replace function public.control_invoice_lines(p_invoice_id bigint, p_lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_inv public.invoices;
  e jsonb;
  v_line_id bigint;
  v_statut text;
  v_note text;
  v_n int;
begin
  if auth.uid() is null then raise exception 'Connexion requise.'; end if;
  select * into v_inv from public.invoices where id = p_invoice_id for update;
  if not found or v_inv.donneur_ordre_id <> auth.uid() then
    raise exception 'Seul le donneur d''ordre destinataire peut contrôler cette facture.';
  end if;
  if v_inv.status <> 'emise' then
    raise exception 'Cette facture n''est plus en attente de règlement (statut : %).', v_inv.status;
  end if;
  if v_inv.paiement_declare_at is not null then
    raise exception 'Un paiement est déjà déclaré pour cette facture : le contrôle n''est plus modifiable.';
  end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Aucune ligne à contrôler.';
  end if;
  if jsonb_array_length(p_lines) > 100 then
    raise exception 'Maximum 100 lignes par contrôle.';
  end if;

  for e in select value from jsonb_array_elements(p_lines) loop
    v_line_id := nullif(e ->> 'line_id', '')::bigint;
    v_statut := e ->> 'statut';
    v_note := nullif(btrim(coalesce(e ->> 'note', '')), '');
    if v_statut is null or v_statut not in ('conforme', 'ecart') then
      raise exception 'Statut de contrôle invalide (conforme ou ecart).';
    end if;
    if v_statut = 'ecart' and (v_note is null or char_length(v_note) < 3) then
      raise exception 'Un écart exige un motif (3 caractères minimum).';
    end if;
    if v_note is not null and char_length(v_note) > 300 then
      raise exception 'Motif trop long (300 caractères maximum).';
    end if;
    update public.invoice_lines
       set controle = v_statut,
           controle_note = case when v_statut = 'ecart' then v_note else null end,
           controle_par = auth.uid(),
           controle_at = now()
     where id = v_line_id and invoice_id = p_invoice_id and active;
    get diagnostics v_n = row_count;
    if v_n = 0 then
      raise exception 'Ligne % introuvable sur cette facture.', v_line_id;
    end if;
  end loop;

  perform public._refresh_invoice_controle(p_invoice_id);
  return public.invoice_control_view(p_invoice_id);
end;
$$;

-- 6) Le donneur d'ordre déclare le règlement de la facture entière
create or replace function public.declare_invoice_payment(
  p_invoice_id bigint, p_mode text, p_reference text default null, p_paid_on date default current_date)
returns public.invoices
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_inv public.invoices;
begin
  if auth.uid() is null then raise exception 'Connexion requise.'; end if;
  select * into v_inv from public.invoices where id = p_invoice_id for update;
  if not found or v_inv.donneur_ordre_id <> auth.uid() then
    raise exception 'Facture introuvable.';
  end if;
  if v_inv.status <> 'emise' then
    raise exception 'Cette facture n''est pas en attente de règlement (statut : %).', v_inv.status;
  end if;
  if v_inv.paiement_declare_at is not null then
    raise exception 'Un paiement est déjà déclaré pour cette facture.';
  end if;
  if v_inv.controle_statut = 'ecart' then
    raise exception 'Cette facture comporte au moins un écart : le paiement est bloqué. Le transporteur doit l''annuler et la rééditer.';
  end if;
  if p_mode is null or p_mode not in ('especes', 'cheque', 'virement', 'traite') then
    raise exception 'Mode de règlement invalide.';
  end if;
  if p_paid_on is null or p_paid_on > current_date then
    raise exception 'Date de règlement invalide.';
  end if;
  update public.invoices
     set paiement_declare_at = now(),
         paiement_declare_par = auth.uid(),
         paiement_declare_date = p_paid_on,
         paiement_declare_mode = p_mode,
         paiement_declare_reference = nullif(btrim(coalesce(p_reference, '')), ''),
         paiement_conteste_at = null,
         paiement_conteste_motif = null
   where id = p_invoice_id
   returning * into v_inv;
  return v_inv;
end;
$$;

-- 7) Le transporteur confirme la réception du paiement : la facture devient « payée »
create or replace function public.confirm_invoice_payment(p_invoice_id bigint)
returns public.invoices
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_inv public.invoices;
begin
  if auth.uid() is null then raise exception 'Connexion requise.'; end if;
  select * into v_inv from public.invoices where id = p_invoice_id for update;
  if not found or v_inv.transporteur_id <> auth.uid() then
    raise exception 'Facture introuvable.';
  end if;
  if v_inv.status <> 'emise' then
    raise exception 'Cette facture n''est pas en attente de règlement (statut : %).', v_inv.status;
  end if;
  if v_inv.paiement_declare_at is null then
    raise exception 'Aucun paiement n''a été déclaré par le donneur d''ordre pour cette facture.';
  end if;
  update public.invoices
     set status = 'payee',
         paid_at = v_inv.paiement_declare_date::timestamptz,
         mode_reglement_effectif = v_inv.paiement_declare_mode,
         reference_reglement = v_inv.paiement_declare_reference,
         paiement_confirme_at = now()
   where id = p_invoice_id
   returning * into v_inv;
  return v_inv;
end;
$$;

-- 8) Le transporteur conteste le paiement déclaré (motif obligatoire) : la facture redevient « à payer »
create or replace function public.dispute_invoice_payment(p_invoice_id bigint, p_motif text)
returns public.invoices
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_inv public.invoices; v_motif text := nullif(btrim(coalesce(p_motif, '')), '');
begin
  if auth.uid() is null then raise exception 'Connexion requise.'; end if;
  if v_motif is null or char_length(v_motif) < 3 then
    raise exception 'Le motif de contestation est obligatoire (3 caractères minimum).';
  end if;
  if char_length(v_motif) > 300 then raise exception 'Motif trop long (300 caractères maximum).'; end if;
  select * into v_inv from public.invoices where id = p_invoice_id for update;
  if not found or v_inv.transporteur_id <> auth.uid() then
    raise exception 'Facture introuvable.';
  end if;
  if v_inv.status <> 'emise' or v_inv.paiement_declare_at is null then
    raise exception 'Aucun paiement déclaré à contester sur cette facture.';
  end if;
  update public.invoices
     set paiement_declare_at = null,
         paiement_declare_par = null,
         paiement_declare_date = null,
         paiement_declare_mode = null,
         paiement_declare_reference = null,
         paiement_conteste_at = now(),
         paiement_conteste_motif = v_motif
   where id = p_invoice_id
   returning * into v_inv;
  return v_inv;
end;
$$;

-- 9) Le transporteur annule sa propre facture (avant tout paiement déclaré) pour la rééditer après un écart
create or replace function public.cancel_my_invoice(p_invoice_id bigint, p_motif text)
returns public.invoices
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_inv public.invoices; v_motif text := nullif(btrim(coalesce(p_motif, '')), '');
begin
  if auth.uid() is null then raise exception 'Connexion requise.'; end if;
  if v_motif is null or char_length(v_motif) < 3 then
    raise exception 'Le motif d''annulation est obligatoire (3 caractères minimum).';
  end if;
  select * into v_inv from public.invoices where id = p_invoice_id for update;
  if not found or v_inv.transporteur_id <> auth.uid() then
    raise exception 'Facture introuvable.';
  end if;
  if v_inv.status <> 'emise' then
    raise exception 'Seule une facture en attente de règlement peut être annulée (statut : %).', v_inv.status;
  end if;
  if v_inv.paiement_declare_at is not null then
    raise exception 'Un paiement est déclaré : confirmez-le ou contestez-le avant d''annuler.';
  end if;
  update public.invoice_lines set active = false where invoice_id = p_invoice_id;
  update public.invoices set status = 'annulee', motif_annulation = v_motif
   where id = p_invoice_id returning * into v_inv;
  return v_inv;
end;
$$;

-- 10) Suivi mission par mission pour le donneur d'ordre (statut dérivé de la facture)
create or replace function public.do_missions_payables()
returns table(
  mission_id bigint, offer_id bigint, date_livraison date, designation text, transporteur_nom text,
  prix_convenu numeric, invoice_id bigint, invoice_numero text, controle text, controle_note text,
  invoice_status text, statut_paiement text)
language sql
security definer
set search_path = pg_catalog, public
as $$
  select m.id, o.id,
         coalesce(m.livraison_confirmee_at, m.dechargement_at)::date,
         'Transport ' || coalesce(wd.name, o.wilaya_depart::text) || ' → ' || coalesce(wa.name, o.wilaya_arrivee::text),
         coalesce(nullif(btrim(t.entreprise), ''), nullif(btrim(concat_ws(' ', t.prenom, t.full_name)), ''), 'Transporteur'),
         p.prix_propose,
         i.id, i.numero, l.controle, l.controle_note, i.status::text,
         case
           when l.id is null then 'non_facturee'
           when i.status = 'payee' then 'payee'
           when i.paiement_declare_at is not null then 'paiement_declare'
           when l.controle = 'ecart' or i.controle_statut = 'ecart' then 'ecart'
           when l.controle = 'conforme' then 'a_payer'
           else 'a_controler'
         end
    from public.missions m
    join public.freight_offers o on o.id = m.offer_id
    left join public.proposals p on p.offer_id = o.id and p.status = 'acceptee' and p.transporteur_id = m.transporteur_id
    left join public.profiles t on t.id = m.transporteur_id
    left join public.wilayas wd on wd.code = o.wilaya_depart
    left join public.wilayas wa on wa.code = o.wilaya_arrivee
    left join public.invoice_lines l on l.mission_id = m.id and l.active
    left join public.invoices i on i.id = l.invoice_id
   where o.donneur_ordre_id = auth.uid() and m.status = 'cloturee'
   order by m.id desc;
$$;

-- 11) Droits : connectés seulement
revoke all on function public.invoice_control_view(bigint) from public, anon;
revoke all on function public.control_invoice_lines(bigint, jsonb) from public, anon;
revoke all on function public.declare_invoice_payment(bigint, text, text, date) from public, anon;
revoke all on function public.confirm_invoice_payment(bigint) from public, anon;
revoke all on function public.dispute_invoice_payment(bigint, text) from public, anon;
revoke all on function public.cancel_my_invoice(bigint, text) from public, anon;
revoke all on function public.do_missions_payables() from public, anon;
grant execute on function public.invoice_control_view(bigint) to authenticated, service_role;
grant execute on function public.control_invoice_lines(bigint, jsonb) to authenticated, service_role;
grant execute on function public.declare_invoice_payment(bigint, text, text, date) to authenticated, service_role;
grant execute on function public.confirm_invoice_payment(bigint) to authenticated, service_role;
grant execute on function public.dispute_invoice_payment(bigint, text) to authenticated, service_role;
grant execute on function public.cancel_my_invoice(bigint, text) to authenticated, service_role;
grant execute on function public.do_missions_payables() to authenticated, service_role;

commit;

notify pgrst, 'reload schema';
