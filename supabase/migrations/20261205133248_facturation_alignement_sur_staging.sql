CREATE OR REPLACE FUNCTION public._refresh_invoice_controle(p_invoice_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_ecart INT;
    v_total INT;
    v_conf INT;
BEGIN
    SELECT
        COUNT(*) FILTER (WHERE controle = 'ecart'),
        COUNT(*),
        COUNT(*) FILTER (WHERE controle = 'conforme')
    INTO v_ecart, v_total, v_conf
    FROM public.invoice_lines
    WHERE invoice_id = p_invoice_id
      AND active;

    UPDATE public.invoices
    SET controle_statut =
        CASE
            WHEN v_ecart > 0 THEN 'ecart'
            WHEN v_total > 0 AND v_conf = v_total THEN 'conforme'
            ELSE 'a_controler'
        END
    WHERE id = p_invoice_id;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.cancel_my_invoice(p_invoice_id bigint, p_motif text)
 RETURNS invoices
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_inv public.invoices;
    v_motif TEXT := NULLIF(btrim(COALESCE(p_motif, '')), '');
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Connexion requise.';
    END IF;

    IF v_motif IS NULL OR char_length(v_motif) < 3 THEN
        RAISE EXCEPTION
            'Le motif d''annulation est obligatoire (3 caractères minimum).';
    END IF;

    IF char_length(v_motif) > 300 THEN
        RAISE EXCEPTION
            'Motif trop long (300 caractères maximum).';
    END IF;

    SELECT *
    INTO v_inv
    FROM public.invoices
    WHERE id = p_invoice_id
    FOR UPDATE;

    IF NOT FOUND OR v_inv.transporteur_id <> auth.uid() THEN
        RAISE EXCEPTION 'Facture introuvable.';
    END IF;

    IF v_inv.status <> 'emise' THEN
        RAISE EXCEPTION
            'Seule une facture en attente de règlement peut être annulée.';
    END IF;

    IF v_inv.paiement_declare_at IS NOT NULL THEN
        RAISE EXCEPTION
            'Un paiement est déclaré : confirmez-le ou contestez-le avant d''annuler.';
    END IF;

    UPDATE public.invoice_lines
    SET active = false
    WHERE invoice_id = p_invoice_id;

    UPDATE public.invoices
    SET
        status = 'annulee',
        motif_annulation = v_motif
    WHERE id = p_invoice_id
    RETURNING * INTO v_inv;

    RETURN v_inv;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.confirm_invoice_payment(p_invoice_id bigint)
 RETURNS invoices
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_inv public.invoices;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Connexion requise.';
    END IF;

    SELECT *
    INTO v_inv
    FROM public.invoices
    WHERE id = p_invoice_id
    FOR UPDATE;

    IF NOT FOUND OR v_inv.transporteur_id <> auth.uid() THEN
        RAISE EXCEPTION 'Facture introuvable.';
    END IF;

    IF v_inv.status <> 'emise' THEN
        RAISE EXCEPTION
            'Cette facture n''est pas en attente de règlement.';
    END IF;

    IF v_inv.paiement_declare_at IS NULL THEN
        RAISE EXCEPTION
            'Aucun paiement déclaré par le donneur d''ordre.';
    END IF;

    UPDATE public.invoices
    SET
        status = 'payee',
        paid_at = v_inv.paiement_declare_date::TIMESTAMPTZ,
        mode_reglement_effectif = v_inv.paiement_declare_mode,
        reference_reglement = v_inv.paiement_declare_reference,
        paiement_confirme_at = now()
    WHERE id = p_invoice_id
    RETURNING * INTO v_inv;

    RETURN v_inv;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.control_invoice_lines(p_invoice_id bigint, p_lines jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_inv public.invoices;
    e JSONB;
    v_line_id BIGINT;
    v_statut TEXT;
    v_note TEXT;
    v_n INT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Connexion requise.';
    END IF;

    SELECT *
    INTO v_inv
    FROM public.invoices
    WHERE id = p_invoice_id
    FOR UPDATE;

    IF NOT FOUND OR v_inv.donneur_ordre_id <> auth.uid() THEN
        RAISE EXCEPTION
            'Seul le donneur d''ordre destinataire peut contrôler cette facture.';
    END IF;

    IF v_inv.status <> 'emise' THEN
        RAISE EXCEPTION
            'Cette facture n''est plus en attente de règlement.';
    END IF;

    IF v_inv.paiement_declare_at IS NOT NULL THEN
        RAISE EXCEPTION
            'Un paiement est déjà déclaré : le contrôle n''est plus modifiable.';
    END IF;

    -- Un écart impose l'annulation et la réémission de la facture.
    IF v_inv.controle_statut = 'ecart' THEN
        RAISE EXCEPTION
            'Un écart a déjà été constaté. Le transporteur doit annuler et réémettre la facture.';
    END IF;

    IF p_lines IS NULL
       OR jsonb_typeof(p_lines) <> 'array'
       OR jsonb_array_length(p_lines) = 0
    THEN
        RAISE EXCEPTION 'Aucune ligne à contrôler.';
    END IF;

    IF jsonb_array_length(p_lines) > 100 THEN
        RAISE EXCEPTION 'Maximum 100 lignes par contrôle.';
    END IF;

    FOR e IN
        SELECT value
        FROM jsonb_array_elements(p_lines)
    LOOP
        v_line_id := NULLIF(e ->> 'line_id', '')::BIGINT;

        -- IMPORTANT : le frontend transmet "controle", pas "statut".
        v_statut := e ->> 'controle';

        v_note := NULLIF(
            btrim(COALESCE(e ->> 'note', '')),
            ''
        );

        IF v_line_id IS NULL THEN
            RAISE EXCEPTION 'Identifiant de ligne manquant.';
        END IF;

        IF v_statut IS NULL
           OR v_statut NOT IN ('conforme', 'ecart')
        THEN
            RAISE EXCEPTION
                'Statut de contrôle invalide (conforme ou ecart).';
        END IF;

        IF v_statut = 'ecart'
           AND (v_note IS NULL OR char_length(v_note) < 3)
        THEN
            RAISE EXCEPTION
                'Un écart exige un motif de 3 caractères minimum.';
        END IF;

        IF v_note IS NOT NULL AND char_length(v_note) > 300 THEN
            RAISE EXCEPTION
                'Motif trop long (300 caractères maximum).';
        END IF;

        UPDATE public.invoice_lines
        SET
            controle = v_statut,
            controle_note =
                CASE
                    WHEN v_statut = 'ecart' THEN v_note
                    ELSE NULL
                END,
            controle_par = auth.uid(),
            controle_at = now()
        WHERE id = v_line_id
          AND invoice_id = p_invoice_id
          AND active;

        GET DIAGNOSTICS v_n = ROW_COUNT;

        IF v_n = 0 THEN
            RAISE EXCEPTION
                'Ligne % introuvable sur cette facture.',
                v_line_id;
        END IF;
    END LOOP;

    PERFORM public._refresh_invoice_controle(p_invoice_id);

    RETURN public.invoice_control_view(p_invoice_id);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.create_invoice(p_mission_ids bigint[], p_delai_paiement integer DEFAULT 0, p_mode_reglement text DEFAULT 'virement'::text, p_timbre numeric DEFAULT 0, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_caller uuid := auth.uid();
    v_ids bigint[];
    v_n int;
    v_count int;
    v_me public.profiles;
    v_donor public.profiles;
    v_bp public.billing_profiles;
    v_donor_ids uuid[];
    v_ht numeric(14,2);
    v_taux numeric(5,2);
    v_tva numeric(14,2);
    v_year int := extract(year from current_date)::int;
    v_seq int;
    v_name text;
    v_donor_name text;
    v_invoice public.invoices;
BEGIN
    SELECT *
    INTO v_me
    FROM public.profiles
    WHERE id = v_caller;

    IF NOT FOUND OR v_me.role <> 'transporteur' OR v_me.status <> 'valide' THEN
        RAISE EXCEPTION 'Réservé aux transporteurs validés.';
    END IF;

    SELECT coalesce(array_agg(DISTINCT x), '{}')
    INTO v_ids
    FROM unnest(p_mission_ids) x;

    v_n := coalesce(array_length(v_ids, 1), 0);

    IF v_n = 0 THEN
        RAISE EXCEPTION 'Aucune mission sélectionnée.';
    END IF;

    IF v_n > 100 THEN
        RAISE EXCEPTION 'Maximum 100 missions par facture.';
    END IF;

    IF p_mode_reglement IS NULL
       OR p_mode_reglement NOT IN ('especes', 'cheque', 'virement', 'traite') THEN
        RAISE EXCEPTION 'Mode de règlement invalide.';
    END IF;

    IF p_delai_paiement IS NULL
       OR p_delai_paiement < 0
       OR p_delai_paiement > 365 THEN
        RAISE EXCEPTION 'Délai de paiement invalide (0 à 365 jours).';
    END IF;

    IF p_timbre IS NULL OR p_timbre < 0 THEN
        RAISE EXCEPTION 'Droit de timbre invalide.';
    END IF;

    SELECT *
    INTO v_bp
    FROM public.billing_profiles
    WHERE transporteur_id = v_caller;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Complétez d''abord votre profil de facturation (régime fiscal, TVA, coordonnées).';
    END IF;

    v_name := coalesce(
        nullif(trim(v_me.entreprise), ''),
        nullif(trim(concat_ws(' ', v_me.prenom, v_me.full_name)), '')
    );

    IF v_name IS NULL
       OR nullif(trim(v_me.adresse), '') IS NULL
       OR nullif(trim(v_me.nif), '') IS NULL THEN
        RAISE EXCEPTION 'Votre profil est incomplet : raison sociale, adresse et NIF sont obligatoires pour facturer.';
    END IF;

    -- Verrouillage des missions sélectionnées.
    PERFORM 1
    FROM public.missions
    WHERE id = ANY(v_ids)
    ORDER BY id
    FOR UPDATE;

    -- Vérification de l'appartenance et de la clôture.
    SELECT count(*)
    INTO v_count
    FROM public.missions
    WHERE id = ANY(v_ids)
      AND transporteur_id = v_caller
      AND status = 'cloturee';

    IF v_count <> v_n THEN
        RAISE EXCEPTION 'Certaines missions ne sont pas facturables (elles ne sont pas à vous ou pas encore clôturées).';
    END IF;

    -- NOUVEAU CONTRÔLE : exclusion explicite de la flotte propre.
    IF EXISTS (
        SELECT 1
        FROM public.missions
        WHERE id = ANY(v_ids)
          AND is_own_fleet = true
    ) THEN
        RAISE EXCEPTION 'Une mission réalisée avec la flotte propre ne peut pas faire l''objet d''une facture transporteur.';
    END IF;

    -- Vérification des missions déjà facturées.
    IF EXISTS (
        SELECT 1
        FROM public.invoice_lines
        WHERE mission_id = ANY(v_ids)
          AND active
    ) THEN
        RAISE EXCEPTION 'Une des missions est déjà facturée.';
    END IF;

    -- Identification du donneur d'ordre.
    SELECT array_agg(DISTINCT o.donneur_ordre_id)
    INTO v_donor_ids
    FROM public.missions m
    JOIN public.freight_offers o ON o.id = m.offer_id
    WHERE m.id = ANY(v_ids);

    IF array_length(v_donor_ids, 1) <> 1 THEN
        RAISE EXCEPTION 'Une facture ne peut concerner qu''un seul donneur d''ordre.';
    END IF;

    SELECT *
    INTO v_donor
    FROM public.profiles
    WHERE id = v_donor_ids[1];

    v_donor_name := coalesce(
        nullif(trim(v_donor.entreprise), ''),
        nullif(trim(concat_ws(' ', v_donor.prenom, v_donor.full_name)), '')
    );

    IF v_donor_name IS NULL
       OR nullif(trim(v_donor.adresse), '') IS NULL THEN
        RAISE EXCEPTION 'Les informations du donneur d''ordre (raison sociale, adresse) sont incomplètes.';
    END IF;

    -- Calcul du montant HT à partir des propositions acceptées.
    SELECT count(*), coalesce(sum(p.prix_propose), 0)
    INTO v_count, v_ht
    FROM public.missions m
    JOIN public.proposals p
      ON p.offer_id = m.offer_id
     AND p.status = 'acceptee'
     AND p.transporteur_id = v_caller
    WHERE m.id = ANY(v_ids);

    IF v_count <> v_n THEN
        RAISE EXCEPTION 'Prix convenu introuvable pour une des missions.';
    END IF;

    -- Calcul de la TVA.
    v_taux := CASE
        WHEN v_bp.regime = 'tva' THEN v_bp.taux_tva
        ELSE 0
    END;

    v_tva := round(v_ht * v_taux / 100, 2);

    -- Génération du numéro de facture.
    INSERT INTO public.invoice_counters (
        transporteur_id,
        annee,
        dernier_numero
    )
    VALUES (v_caller, v_year, 1)
    ON CONFLICT (transporteur_id, annee)
    DO UPDATE SET
        dernier_numero = public.invoice_counters.dernier_numero + 1
    RETURNING dernier_numero INTO v_seq;

    -- Création de la facture.
    INSERT INTO public.invoices (
        numero,
        transporteur_id,
        donneur_ordre_id,
        date_echeance,
        delai_paiement,
        mode_reglement_prevu,
        emetteur,
        client,
        montant_ht,
        taux_tva,
        montant_tva,
        timbre_fiscal,
        montant_ttc,
        notes
    )
    VALUES (
        lpad(v_seq::text, 4, '0') || '/' || v_year,
        v_caller,
        v_donor_ids[1],
        CASE
            WHEN p_delai_paiement > 0
            THEN current_date + p_delai_paiement
        END,
        p_delai_paiement,
        p_mode_reglement,
        jsonb_build_object(
            'raison_sociale', v_name,
            'adresse', v_me.adresse,
            'nif', v_me.nif,
            'nrc', v_me.nrc,
            'nis', v_bp.nis,
            'article_imposition', v_bp.article_imposition,
            'rib', v_bp.rib,
            'regime', v_bp.regime,
            'telephone', v_me.phone,
            'mentions_legales', v_bp.mentions_legales
        ),
        jsonb_build_object(
            'raison_sociale', v_donor_name,
            'adresse', v_donor.adresse,
            'nif', v_donor.nif,
            'nrc', v_donor.nrc
        ),
        v_ht,
        v_taux,
        v_tva,
        p_timbre,
        v_ht + v_tva + p_timbre,
        nullif(trim(p_notes), '')
    )
    RETURNING * INTO v_invoice;

    -- Création des lignes de facture.
    INSERT INTO public.invoice_lines (
        invoice_id,
        mission_id,
        offer_id,
        designation,
        date_prestation,
        quantite,
        prix_unitaire_ht,
        montant_ht
    )
    SELECT
        v_invoice.id,
        m.id,
        o.id,
        'Transport '
            || coalesce(wd.name, o.wilaya_depart::text)
            || ' → '
            || coalesce(wa.name, o.wilaya_arrivee::text)
            || ' — '
            || coalesce(
                nullif(trim(o.type_marchandise), ''),
                nullif(trim(o.description), ''),
                'marchandise'
            )
            || ' (offre n° ' || o.id || ')',
        coalesce(m.dechargement_at, m.livraison_confirmee_at)::date,
        1,
        p.prix_propose,
        p.prix_propose
    FROM public.missions m
    JOIN public.freight_offers o ON o.id = m.offer_id
    JOIN public.proposals p
      ON p.offer_id = o.id
     AND p.status = 'acceptee'
     AND p.transporteur_id = v_caller
    LEFT JOIN public.wilayas wd ON wd.code = o.wilaya_depart
    LEFT JOIN public.wilayas wa ON wa.code = o.wilaya_arrivee
    WHERE m.id = ANY(v_ids)
    ORDER BY m.id;

    RETURN to_jsonb(v_invoice)
        || jsonb_build_object(
            'lines',
            (
                SELECT jsonb_agg(to_jsonb(l) ORDER BY l.id)
                FROM public.invoice_lines l
                WHERE l.invoice_id = v_invoice.id
            )
        );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.declare_invoice_payment(p_invoice_id bigint, p_mode text, p_reference text DEFAULT NULL::text, p_paid_on date DEFAULT CURRENT_DATE)
 RETURNS invoices
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_inv public.invoices;
    v_total INT;
    v_non_conformes INT;
    v_reference TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Connexion requise.';
    END IF;

    SELECT *
    INTO v_inv
    FROM public.invoices
    WHERE id = p_invoice_id
    FOR UPDATE;

    IF NOT FOUND OR v_inv.donneur_ordre_id <> auth.uid() THEN
        RAISE EXCEPTION 'Facture introuvable.';
    END IF;

    IF v_inv.status <> 'emise' THEN
        RAISE EXCEPTION
            'Cette facture n''est pas en attente de règlement.';
    END IF;

    IF v_inv.paiement_declare_at IS NOT NULL THEN
        RAISE EXCEPTION
            'Un paiement est déjà déclaré pour cette facture.';
    END IF;

    IF p_mode IS NULL
       OR p_mode NOT IN ('especes', 'cheque', 'virement', 'traite')
    THEN
        RAISE EXCEPTION 'Mode de règlement invalide.';
    END IF;

    IF p_paid_on IS NULL OR p_paid_on > CURRENT_DATE THEN
        RAISE EXCEPTION 'Date de règlement invalide.';
    END IF;

    v_reference := NULLIF(btrim(COALESCE(p_reference, '')), '');

    IF v_reference IS NOT NULL AND char_length(v_reference) > 255 THEN
        RAISE EXCEPTION
            'La référence de paiement ne doit pas dépasser 255 caractères.';
    END IF;

    -- Vérification directe de toutes les lignes actives.
    SELECT
        COUNT(*),
        COUNT(*) FILTER (WHERE controle <> 'conforme')
    INTO v_total, v_non_conformes
    FROM public.invoice_lines
    WHERE invoice_id = p_invoice_id
      AND active;

    IF v_total = 0 THEN
        RAISE EXCEPTION
            'Impossible de déclarer le paiement : aucune ligne active.';
    END IF;

    IF v_inv.controle_statut <> 'conforme'
       OR v_non_conformes > 0
    THEN
        RAISE EXCEPTION
            'Paiement bloqué : toutes les lignes doivent être contrôlées et conformes.';
    END IF;

    UPDATE public.invoices
    SET
        paiement_declare_at = now(),
        paiement_declare_par = auth.uid(),
        paiement_declare_date = p_paid_on,
        paiement_declare_mode = p_mode,
        paiement_declare_reference = v_reference,
        paiement_conteste_at = NULL,
        paiement_conteste_motif = NULL
    WHERE id = p_invoice_id
    RETURNING * INTO v_inv;

    RETURN v_inv;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.dispute_invoice_payment(p_invoice_id bigint, p_motif text)
 RETURNS invoices
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_inv public.invoices;
    v_motif TEXT := NULLIF(btrim(COALESCE(p_motif, '')), '');
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Connexion requise.';
    END IF;

    IF v_motif IS NULL OR char_length(v_motif) < 3 THEN
        RAISE EXCEPTION
            'Le motif de contestation est obligatoire (3 caractères minimum).';
    END IF;

    IF char_length(v_motif) > 300 THEN
        RAISE EXCEPTION
            'Motif trop long (300 caractères maximum).';
    END IF;

    SELECT *
    INTO v_inv
    FROM public.invoices
    WHERE id = p_invoice_id
    FOR UPDATE;

    IF NOT FOUND OR v_inv.transporteur_id <> auth.uid() THEN
        RAISE EXCEPTION 'Facture introuvable.';
    END IF;

    IF v_inv.status <> 'emise'
       OR v_inv.paiement_declare_at IS NULL
    THEN
        RAISE EXCEPTION
            'Aucun paiement déclaré à contester sur cette facture.';
    END IF;

    UPDATE public.invoices
    SET
        paiement_declare_at = NULL,
        paiement_declare_par = NULL,
        paiement_declare_date = NULL,
        paiement_declare_mode = NULL,
        paiement_declare_reference = NULL,
        paiement_conteste_at = now(),
        paiement_conteste_motif = v_motif
    WHERE id = p_invoice_id
    RETURNING * INTO v_inv;

    RETURN v_inv;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.do_missions_payables()
 RETURNS TABLE(mission_id bigint, offer_id bigint, date_livraison date, designation text, transporteur_nom text, prix_convenu numeric, invoice_id bigint, invoice_numero text, controle text, controle_note text, invoice_status text, statut_paiement text)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
    SELECT
        m.id,
        o.id,

        COALESCE(
            m.livraison_confirmee_at,
            m.dechargement_at
        )::DATE,

        'Transport '
        || COALESCE(wd.name, o.wilaya_depart::TEXT)
        || ' → '
        || COALESCE(wa.name, o.wilaya_arrivee::TEXT),

        COALESCE(
            NULLIF(btrim(t.entreprise), ''),
            NULLIF(btrim(concat_ws(' ', t.prenom, t.full_name)), ''),
            'Transporteur'
        ),

        p.prix_propose,

        i.id,
        i.numero,
        l.controle,
        l.controle_note,
        i.status::TEXT,

        CASE
            WHEN l.id IS NULL THEN 'non_facturee'
            WHEN i.status = 'payee' THEN 'payee'
            WHEN i.paiement_declare_at IS NOT NULL THEN 'paiement_declare'
            WHEN l.controle = 'ecart'
                 OR i.controle_statut = 'ecart'
                THEN 'ecart'
            WHEN l.controle = 'conforme' THEN 'a_payer'
            ELSE 'a_controler'
        END

    FROM public.missions m

    JOIN public.freight_offers o
        ON o.id = m.offer_id

    LEFT JOIN public.proposals p
        ON p.offer_id = o.id
       AND p.status = 'acceptee'
       AND p.transporteur_id = m.transporteur_id

    LEFT JOIN public.profiles t
        ON t.id = m.transporteur_id

    LEFT JOIN public.wilayas wd
        ON wd.code = o.wilaya_depart

    LEFT JOIN public.wilayas wa
        ON wa.code = o.wilaya_arrivee

    LEFT JOIN public.invoice_lines l
        ON l.mission_id = m.id
       AND l.active

    LEFT JOIN public.invoices i
        ON i.id = l.invoice_id

    WHERE o.donneur_ordre_id = auth.uid()
      AND m.status = 'cloturee'
      AND NOT m.is_own_fleet

    ORDER BY m.id DESC;
$function$
;

CREATE OR REPLACE FUNCTION public.invoice_control_view(p_invoice_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_inv public.invoices;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Connexion requise.';
    END IF;

    SELECT *
    INTO v_inv
    FROM public.invoices
    WHERE id = p_invoice_id;

    IF NOT FOUND
       OR NOT (
           v_inv.donneur_ordre_id = auth.uid()
           OR v_inv.transporteur_id = auth.uid()
           OR public.is_admin()
       )
    THEN
        RAISE EXCEPTION 'Facture introuvable.';
    END IF;

    RETURN jsonb_build_object(
        'invoice', to_jsonb(v_inv),
        'lines',
        COALESCE(
            (
                SELECT jsonb_agg(
                    jsonb_build_object(
                        'line_id', l.id,
                        'mission_id', l.mission_id,
                        'offer_id', l.offer_id,
                        'designation', l.designation,
                        'date_prestation', l.date_prestation,
                        'montant_ht', l.montant_ht,
                        'controle', l.controle,
                        'controle_note', l.controle_note,
                        'controle_at', l.controle_at,
                        'mission_status', m.status,
                        'livraison_confirmee_at', m.livraison_confirmee_at,
                        'reserves',
                        COALESCE(
                            (
                                SELECT jsonb_agg(
                                    jsonb_build_object(
                                        'phase', r.phase,
                                        'auteur_role', r.auteur_role,
                                        'texte', r.texte
                                    )
                                    ORDER BY r.id
                                )
                                FROM public.mission_reserves r
                                WHERE r.mission_id = l.mission_id
                            ),
                            '[]'::jsonb
                        )
                    )
                    ORDER BY l.id
                )
                FROM public.invoice_lines l
                JOIN public.missions m ON m.id = l.mission_id
                WHERE l.invoice_id = p_invoice_id
                  AND l.active
            ),
            '[]'::jsonb
        )
    );
END;
$function$
;;
