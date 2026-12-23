import { supabase, getCurrentProfile } from "./supabase";
import {
  adaptSupabaseProfile,
  type SupabaseProfileRow,
} from "./profileAdapter";
import type {
  UserProfile,
  MoyenTransport,
  OffreFret,
  PropositionPrix,
  Facture,
  OfferAudience,
} from "../types";
import { MoyenType, OffreStatus, FactureStatus } from "../types";

export async function loadProfiles(): Promise<UserProfile[]> {
  const { data, error } = await supabase
    .from("profiles")
    .select("*")
    .order("created_at", { ascending: false })
    .limit(200);
  if (error) {
    console.error("loadProfiles:", error.message);
    return [];
  }
  return (data as SupabaseProfileRow[]).map(adaptSupabaseProfile);
}

export async function loadVehicles(): Promise<MoyenTransport[]> {
  const { data, error } = await supabase
    .from("vehicles")
    .select("*")
    .order("created_at", { ascending: false })
    .limit(500);
  if (error) {
    console.error("loadVehicles:", error.message);
    return [];
  }
  return (data as any[]).map((v) => ({
    id: String(v.id),
    transporteurId: v.transporteur_id,
    type: (v.type as MoyenType) ?? MoyenType.CamionPorteur,
    marque: v.marque ?? v.type ?? "",
    modele: v.modele ?? "",
    largeur: v.largeur_m != null ? Number(v.largeur_m) : undefined,
    hauteur: v.hauteur_m != null ? Number(v.hauteur_m) : undefined,
    equipements: v.equipements ?? undefined,
    assuranceValideDate: v.assurance_valide_date ?? undefined,
    techniqueValideDate: v.controle_technique_date ?? undefined,
    immatriculation: v.immatriculation ?? "",
    poidsUtileMax: v.capacite_kg ? v.capacite_kg / 1000 : 0,
    longueurMax: v.longueur_m != null ? Number(v.longueur_m) : 0,
    wilaya: v.wilaya_base ? String(v.wilaya_base) : undefined,
    disponibilite: v.is_available ? "Disponible" : "Occupé",
    desactive: Boolean(v.suspendu_abonnement),
  }));
}

async function loadFreightOffersRaw(): Promise<OffreFret[]> {
  const { data, error } = await supabase
    .from("freight_offers")
    .select(
      "*, wilaya_depart_data:wilayas!freight_offers_wilaya_depart_fkey(name), wilaya_arrivee_data:wilayas!freight_offers_wilaya_arrivee_fkey(name)",
    )
    .order("created_at", { ascending: false })
    .limit(200);
  if (error) {
    console.error("loadFreightOffers:", error.message);
    return [];
  }
  return (data as any[]).map((o) => ({
    id: String(o.id),
    audience: (o.audience ?? "public") as OfferAudience,
    donneurId: o.donneur_ordre_id,
    donneurRaisonSociale: "",
    depart: o.wilaya_depart_data?.name ?? String(o.wilaya_depart),
    arrivee: o.wilaya_arrivee_data?.name ?? String(o.wilaya_arrivee),
    departDetails: o.point_repere_depart ?? "",
    arriveeDetails: o.point_repere_arrivee ?? "",
    dateChargement:
      o.date_enlevement_souhaitee ?? o.created_at?.slice(0, 10) ?? "",
    dateLivraison:
      o.date_enlevement_souhaitee ?? o.created_at?.slice(0, 10) ?? "",
    poids: o.poids_kg ? o.poids_kg / 1000 : 0,
    longueurExigee: o.longueur_exigee_m ?? undefined,
    marchandise: o.type_marchandise ?? o.description ?? "",
    moyenExige: (o.type_moyen_exige as MoyenType) ?? MoyenType.CamionPorteur,
    nombreVoyages: o.nombre_voyages ?? 1,
    prixFixe: o.prix_propose ?? undefined,
    commentaire: o.description ?? "",
    status:
      (
        {
          ouverte: OffreStatus.Publie,
          attribuee: OffreStatus.Attribue,
          en_cours: OffreStatus.Charge,
          decharge: OffreStatus.Decharge,
          livree: OffreStatus.Valide,
          annulee: OffreStatus.Annule,
        } as any
      )[o.status] ?? OffreStatus.Publie,
    contratLogistiquePath: o.contrat_logistique_path ?? undefined,
    reserves: o.reserves ?? undefined,
    reservesChargement: o.reserves_chargement ?? undefined,
    reservesLivraison: o.reserves_livraison ?? undefined,
    chauffeurId: o.chauffeur_id ?? undefined,
    chauffeurSignaleProbleme: o.chauffeur_signale_probleme ?? undefined,
    dateCreation: o.created_at?.slice(0, 10) ?? "",
  }));
}

async function loadProposalsRaw(): Promise<PropositionPrix[]> {
  const { data, error } = await supabase
    .from("proposals")
    .select("*")
    .order("created_at", { ascending: false })
    .limit(500);
  if (error) {
    console.error("loadProposals:", error.message);
    return [];
  }
  // Les propositions caduques (offre modifiée) restent en base mais ne sont plus affichées
  return (data as any[]).filter((p) => p.cloture_motif !== "offre_modifiee").map((p) => ({
    id: String(p.id),
    offreId: String(p.offer_id),
    transporteurId: p.transporteur_id,
    transporteurRaisonSociale: "",
    moyenId: p.vehicle_id ? String(p.vehicle_id) : "",
    prixPropose: p.prix_propose ?? 0,
    commentaire: p.message ?? "",
    status:
      (
        {
          en_attente: "En attente",
          acceptee: "Accepté",
          refusee: "Rejeté",
          retiree: "Rejeté",
        } as any
      )[p.status] ?? "En attente",
    motifRejet: undefined,
  }));
}

export async function loadInvoices(): Promise<Facture[]> {
  const { data, error } = await supabase
    .from("invoices")
    .select("*, invoice_lines(offer_id, active)")
    .order("id", { ascending: false })
    .limit(200);
  if (error) {
    console.error("loadInvoices:", error.message);
    return [];
  }
  return (data as any[])
    .filter((inv) => inv.status !== "annulee")
    .map((inv) => ({
    id: String(inv.numero),
    montantTtc: Number(inv.montant_ttc ?? 0),
    dateEcheance: inv.date_echeance ?? null,
    prestation: `${(inv.invoice_lines ?? []).length} mission(s) de transport`,
    offreId: String(inv.invoice_lines?.[0]?.offer_id ?? ""),
    donneurId: inv.donneur_ordre_id,
    transporteurId: inv.transporteur_id,
    montant: Number(inv.montant_ht ?? 0),
    status:
      ({
        brouillon: FactureStatus.NonFacture,
        emise: FactureStatus.Transmise,
        payee: FactureStatus.Reglee,
        annulee: FactureStatus.NonFacture,
      } as any)[inv.status] ?? FactureStatus.NonFacture,
    dateEmission: String(inv.date_emission ?? "").slice(0, 10),
    dateReglement: inv.paid_at ? String(inv.paid_at).slice(0, 10) : undefined,
  })) as any;
}

export interface WilayaRow {
  code: number;
  fr: string;
  ar: string;
}

export async function loadWilayas(): Promise<WilayaRow[]> {
  const { data, error } = await supabase
    .from("wilayas")
    .select("code, name, name_ar")
    .order("code", { ascending: true });
  if (error) {
    console.error("loadWilayas:", error.message);
    return [];
  }
  return (data as any[]).map((w) => ({
    code: w.code,
    fr: w.name,
    ar: w.name_ar ?? w.name,
  }));
}

export interface CommuneRow {
  id: number;
  wilaya_code: number;
  name: string;
  name_ar: string | null;
}

export async function loadCommunes(): Promise<CommuneRow[]> {
  const { data, error } = await supabase
    .from("communes")
    .select("id, wilaya_code, name, name_ar")
    .order("wilaya_code", { ascending: true })
    .order("name", { ascending: true });
  if (error) {
    console.error("loadCommunes:", error.message);
    return [];
  }
  return data as CommuneRow[];
}

export interface AppData {
  profiles: UserProfile[];
  vehicles: MoyenTransport[];
  offers: OffreFret[];
  proposals: PropositionPrix[];
  invoices: Facture[];
  currentUser: UserProfile | null;
  wilayas: WilayaRow[];
  communes: CommuneRow[];
}

export interface AppData {
  profiles: UserProfile[];
  vehicles: MoyenTransport[];
  offers: OffreFret[];
  proposals: PropositionPrix[];
  invoices: Facture[];
  currentUser: UserProfile | null;
  wilayas: WilayaRow[];
  communes: CommuneRow[];
  missions: MissionRow[];
}

export async function loadAppData(): Promise<AppData> {
  const [
    profiles,
    vehicles,
    offers,
    proposals,
    invoices,
    profileRow,
    wilayas,
    communes,
    missions,
  ] = await Promise.all([
    loadProfiles(),
    loadVehicles(),
    loadFreightOffers(),
    loadProposals(),
    loadInvoices(),
    getCurrentProfile(),
    loadWilayas(),
    loadCommunes(),
    loadMissions(),
  ]);
  const currentUser = profileRow
    ? adaptSupabaseProfile(profileRow as SupabaseProfileRow)
    : null;
  return {
    profiles,
    vehicles,
    offers,
    proposals,
    invoices,
    currentUser,
    wilayas,
    communes,
    missions,
  };
}
export interface MissionRow {
  id: string;
  offreId: string;
  transporteurId: string | null;
  chauffeurId: string | null;
  vehicleId: string | null;
  status: string;
  dechargementAt: string | null;
  livraisonConfirmeeAt: string | null;
}

export async function loadMissions(): Promise<MissionRow[]> {
  const { data, error } = await supabase
    .from("missions")
    .select(
      "id, offer_id, transporteur_id, chauffeur_id, vehicle_id, status, dechargement_at, livraison_confirmee_at",
    )
    .order("created_at", { ascending: false })
    .limit(500);
  if (error) {
    console.error("loadMissions:", error.message);
    return [];
  }
  return (data as any[]).map((m) => ({
    id: String(m.id),
    offreId: String(m.offer_id),
    transporteurId: m.transporteur_id ?? null,
    chauffeurId: m.chauffeur_id ?? null,
    vehicleId: m.vehicle_id ? String(m.vehicle_id) : null,
    status: m.status,
    dechargementAt: m.dechargement_at ?? null,
    livraisonConfirmeeAt: m.livraison_confirmee_at ?? null,
  }));
}

// --- Noms des contreparties (le transporteur ne peut pas lire le profil du donneur, et inversement) ---
type Party = { name: string; phone?: string };

export async function loadParties(): Promise<Record<string, Party>> {
  const parties: Record<string, Party> = {};
  const { data: auth } = await supabase.auth.getUser();
  const uid = auth?.user?.id;
  if (!uid) return parties;

  const [own, others] = await Promise.all([
    supabase.from("profiles").select("id, entreprise, prenom, full_name").eq("id", uid).maybeSingle(),
    supabase.rpc("get_counterparties"),
  ]);

  if (own.data) {
    const o: any = own.data;
    parties[uid] = {
      name: (o.entreprise || "").trim() || [o.prenom, o.full_name].filter(Boolean).join(" "),
    };
  }
  if (others.error) {
    console.error("loadParties:", others.error.message);
  } else {
    for (const r of (others.data as any[]) ?? []) {
      parties[r.id] = { name: r.display_name ?? "", phone: r.phone ?? undefined };
    }
  }
  return parties;
}

export async function loadFreightOffers(): Promise<OffreFret[]> {
  const [offers, parties] = await Promise.all([loadFreightOffersRaw(), loadParties()]);
  return offers.map((o) => ({
    ...o,
    donneurRaisonSociale: parties[o.donneurId]?.name || o.donneurRaisonSociale,
  }));
}

export async function loadProposals(): Promise<PropositionPrix[]> {
  const [proposals, parties] = await Promise.all([loadProposalsRaw(), loadParties()]);
  return proposals.map((p) => ({
    ...p,
    transporteurRaisonSociale: parties[p.transporteurId]?.name || p.transporteurRaisonSociale,
  }));
}

// --- Coordonnées réelles des parties d'une mission (clé : n° d'offre) ---
export interface MissionDetails {
  missionId: string;
  offreId: string;
  donneurNom: string | null;
  donneurTel: string | null;
  transporteurNom: string | null;
  transporteurTel: string | null;
  chauffeurNom: string | null;
  chauffeurTel: string | null;
  vehiculeType: string | null;
  vehiculeImmatriculation: string | null;
  vehiculeCapaciteT: number | null;
}

export async function loadMissionDetails(): Promise<Record<string, MissionDetails>> {
  const { data, error } = await supabase.rpc("get_my_mission_details");
  if (error) {
    console.error("loadMissionDetails:", error.message);
    return {};
  }
  const out: Record<string, MissionDetails> = {};
  for (const r of (data as any[]) ?? []) {
    out[String(r.offer_id)] = {
      missionId: String(r.mission_id),
      offreId: String(r.offer_id),
      donneurNom: r.donneur_nom ?? null,
      donneurTel: r.donneur_tel ?? null,
      transporteurNom: r.transporteur_nom ?? null,
      transporteurTel: r.transporteur_tel ?? null,
      chauffeurNom: r.chauffeur_nom ?? null,
      chauffeurTel: r.chauffeur_tel ?? null,
      vehiculeType: r.vehicule_type ?? null,
      vehiculeImmatriculation: r.vehicule_immatriculation ?? null,
      vehiculeCapaciteT: r.vehicule_capacite_kg ? Number(r.vehicule_capacite_kg) / 1000 : null,
    };
  }
  return out;
}
