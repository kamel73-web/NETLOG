BEGIN;

CREATE OR REPLACE FUNCTION public.control_invoice_lines(
    p_invoice_id bigint,
    p_lines jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
    v_inv public.invoices;
    e jsonb;
    v_line_id bigint;
    v_statut text;
    v_note text;
    v_n int;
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
            'Cette facture n''est plus en attente de règlement (statut : %).',
            v_inv.status;
    END IF;

    -- Verrouillage définitif après constatation d'un écart.
    IF v_inv.controle_statut = 'ecart' THEN
        RAISE EXCEPTION
            'Cette facture comporte déjà un écart. Le transporteur doit l''annuler et la rééditer.';
    END IF;

    IF v_inv.paiement_declare_at IS NOT NULL THEN
        RAISE EXCEPTION
            'Un paiement est déjà déclaré pour cette facture : le contrôle n''est plus modifiable.';
    END IF;

    IF p_lines IS NULL
       OR jsonb_typeof(p_lines) <> 'array'
       OR jsonb_array_length(p_lines) = 0 THEN
        RAISE EXCEPTION 'Aucune ligne à contrôler.';
    END IF;

    IF jsonb_array_length(p_lines) > 100 THEN
        RAISE EXCEPTION 'Maximum 100 lignes par contrôle.';
    END IF;

    -- Interdire le contrôle multiple d'une même ligne dans une opération.
    IF EXISTS (
        SELECT 1
        FROM jsonb_array_elements(p_lines) AS item(value)
        WHERE NULLIF(item.value ->> 'line_id', '') IS NOT NULL
        GROUP BY NULLIF(item.value ->> 'line_id', '')::bigint
        HAVING COUNT(*) > 1
    ) THEN
        RAISE EXCEPTION
            'Une même ligne ne peut être contrôlée qu''une seule fois par opération.';
    END IF;

    FOR e IN
        SELECT value
        FROM jsonb_array_elements(p_lines)
    LOOP
        v_line_id := NULLIF(e ->> 'line_id', '')::bigint;
        v_statut := e ->> 'statut';
        v_note := NULLIF(BTRIM(COALESCE(e ->> 'note', '')), '');

        IF v_statut IS NULL
           OR v_statut NOT IN ('conforme', 'ecart') THEN
            RAISE EXCEPTION
                'Statut de contrôle invalide (conforme ou ecart).';
        END IF;

        IF v_statut = 'ecart'
           AND (v_note IS NULL OR CHAR_LENGTH(v_note) < 3) THEN
            RAISE EXCEPTION
                'Un écart exige un motif (3 caractères minimum).';
        END IF;

        IF v_note IS NOT NULL AND CHAR_LENGTH(v_note) > 300 THEN
            RAISE EXCEPTION
                'Motif trop long (300 caractères maximum).';
        END IF;

        UPDATE public.invoice_lines
        SET controle = v_statut,
            controle_note = CASE
                WHEN v_statut = 'ecart' THEN v_note
                ELSE NULL
            END,
            controle_par = auth.uid(),
            controle_at = NOW()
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
$function$;

NOTIFY pgrst, 'reload schema';

COMMIT;
