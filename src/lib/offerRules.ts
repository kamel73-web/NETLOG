import { supabase } from "./supabase";

/** Champs modifiables d'une offre ouverte (noms des colonnes en base). */
export type OfferChanges = Partial<{
  wilaya_depart: number;
  wilaya_arrivee: number;
  point_repere_depart: string;
  point_repere_arrivee: string;
  description: string;
  poids_kg: number;
  type_marchandise: string;
  prix_propose: number;
  date_enlevement_souhaitee: string;
  type_moyen_exige: string;
  nombre_voyages: number;
}>;

export async function updateFreightOffer(offerId: string, changes: OfferChanges) {
  const { data, error } = await supabase.rpc("update_freight_offer", {
    p_offer_id: Number(offerId),
    p_changes: changes,
  });
  if (error) throw new Error(error.message);
  return data as { changed: boolean; propositions_annulees: number };
}

export async function cancelFreightOffer(offerId: string, motif: string) {
  const { error } = await supabase.rpc("cancel_freight_offer", {
    p_offer_id: Number(offerId),
    p_motif: motif.trim() || null,
  });
  if (error) throw new Error(error.message);
}
