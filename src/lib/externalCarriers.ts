import { supabase } from "./supabase";

/**
 * Transporteurs affiliés NON abonnés à NETLOG (phase 1 : fiches + liens d'invitation).
 * Aucun compte n'est créé : le transporteur recevra un lien personnel, sécurisé, sans mot de passe.
 */

/** Passe à true quand la page d'accès publique du transporteur (phase 2) est en ligne. */
export const EXTERNAL_PORTAL_READY = false;

export interface ExternalCarrier {
  id: string;
  nom: string;
  telephone: string | null;
  email: string | null;
  wilaya_code: number | null;
  wilaya: string | null;
  contact_nom: string | null;
  observations: string | null;
  created_at: string;
  invitation_statut: "aucune" | "active" | "expiree";
  invitation_created_at: string | null;
  invitation_expires_at: string | null;
  nb_propositions: number;
  nb_acceptees: number;
  nb_en_cours: number;
  nb_terminees: number;
}

export interface ExternalCarrierInput {
  nom: string;
  telephone: string;
  email: string;
  wilaya: number | null;
  contact: string;
  observations: string;
}

export interface InvitationLink {
  url: string;
  expiresAt: string;
}

export interface InvitationState {
  statut: "aucune" | "active" | "expiree";
  link: InvitationLink | null;
}

export interface Wilaya {
  code: number;
  name: string;
}

const fail = (e: { message: string } | null) => {
  if (e) throw new Error(e.message);
};
const num = (v: unknown): number => (v == null ? 0 : Number(v));
const blank = (s: string) => (s.trim() === "" ? null : s.trim());

/** Adresse personnelle du transporteur. La route publique (#/e/…) est activée en phase 2. */
export function invitationUrl(token: string): string {
  return `${window.location.origin}${window.location.pathname}#/e/${token}`;
}

export async function loadWilayas(): Promise<Wilaya[]> {
  const { data, error } = await supabase.from("wilayas").select("code, name").order("code");
  fail(error);
  return ((data as any[]) ?? []).map((w) => ({ code: Number(w.code), name: String(w.name) }));
}

export async function listMyExternalCarriers(): Promise<ExternalCarrier[]> {
  const { data, error } = await supabase.rpc("list_my_external_carriers");
  fail(error);
  return ((data as any[]) ?? []).map((r) => ({
    id: r.id,
    nom: r.nom,
    telephone: r.telephone ?? null,
    email: r.email ?? null,
    wilaya_code: r.wilaya_code == null ? null : Number(r.wilaya_code),
    wilaya: r.wilaya ?? null,
    contact_nom: r.contact_nom ?? null,
    observations: r.observations ?? null,
    created_at: r.created_at,
    invitation_statut: r.invitation_statut,
    invitation_created_at: r.invitation_created_at ?? null,
    invitation_expires_at: r.invitation_expires_at ?? null,
    nb_propositions: num(r.nb_propositions),
    nb_acceptees: num(r.nb_acceptees),
    nb_en_cours: num(r.nb_en_cours),
    nb_terminees: num(r.nb_terminees),
  }));
}

export async function createExternalCarrier(input: ExternalCarrierInput): Promise<{ id: string; link: InvitationLink }> {
  const { data, error } = await supabase.rpc("create_external_carrier", {
    p_nom: input.nom.trim(),
    p_telephone: blank(input.telephone),
    p_email: blank(input.email),
    p_wilaya: input.wilaya,
    p_contact: blank(input.contact),
    p_observations: blank(input.observations),
  });
  fail(error);
  return { id: data.id, link: { url: invitationUrl(data.token), expiresAt: data.expires_at } };
}

export async function updateExternalCarrier(id: string, input: ExternalCarrierInput): Promise<void> {
  const { error } = await supabase.rpc("update_external_carrier", {
    p_carrier_id: id,
    p_nom: input.nom.trim(),
    p_telephone: blank(input.telephone),
    p_email: blank(input.email),
    p_wilaya: input.wilaya,
    p_contact: blank(input.contact),
    p_observations: blank(input.observations),
  });
  fail(error);
}

export async function getExternalInvitation(id: string): Promise<InvitationState> {
  const { data, error } = await supabase.rpc("get_external_invitation", { p_carrier_id: id });
  fail(error);
  if (data?.statut === "active" && data.token) {
    return { statut: "active", link: { url: invitationUrl(data.token), expiresAt: data.expires_at } };
  }
  return { statut: data?.statut === "expiree" ? "expiree" : "aucune", link: null };
}

export async function renewExternalInvitation(id: string, days = 30): Promise<InvitationLink> {
  const { data, error } = await supabase.rpc("renew_external_invitation", { p_carrier_id: id, p_days: days });
  fail(error);
  return { url: invitationUrl(data.token), expiresAt: data.expires_at };
}

export async function revokeExternalInvitation(id: string): Promise<void> {
  const { error } = await supabase.rpc("revoke_external_invitation", { p_carrier_id: id });
  fail(error);
}

export async function removeExternalCarrier(id: string): Promise<void> {
  const { error } = await supabase.rpc("remove_external_carrier", { p_carrier_id: id });
  fail(error);
}

/* ---------- Partage du lien : copie, WhatsApp, e-mail, menu de partage du téléphone ---------- */

const dmy = (d: string) => d.slice(0, 10).split("-").reverse().join("/");

export function buildShareMessage(ownerName: string, link: InvitationLink): string {
  return (
    `Bonjour, ${ownerName} vous invite à répondre à ses demandes de transport sur NETLOG, sans créer de compte.\n` +
    `Ouvrez votre lien personnel : ${link.url}\n` +
    `Valable jusqu'au ${dmy(link.expiresAt)}. Ne le transmettez à personne.`
  );
}

/** 0550123456 -> 213550123456 (format international attendu par WhatsApp). */
function internationalNumber(tel: string | null): string | null {
  if (!tel) return null;
  const digits = tel.replace(/\D/g, "");
  if (/^0\d{8,9}$/.test(digits)) return `213${digits.slice(1)}`;
  if (/^213\d{9}$/.test(digits)) return digits;
  return null;
}

/** Lien WhatsApp ; sans numéro, WhatsApp laisse choisir le destinataire. */
export function whatsappUrl(tel: string | null, message: string): string {
  const n = internationalNumber(tel);
  return `https://wa.me/${n ?? ""}?text=${encodeURIComponent(message)}`;
}

export function mailtoUrl(email: string, message: string): string {
  return `mailto:${encodeURIComponent(email)}?subject=${encodeURIComponent("Invitation NETLOG")}&body=${encodeURIComponent(message)}`;
}

/** Menu de partage du téléphone : permet d'utiliser n'importe quelle application installée. */
export function canNativeShare(): boolean {
  return typeof navigator !== "undefined" && typeof (navigator as any).share === "function";
}

export async function nativeShare(message: string): Promise<void> {
  await (navigator as any).share({ title: "Invitation NETLOG", text: message });
}

export async function copyText(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    try {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.style.position = "fixed";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.select();
      const ok = document.execCommand("copy");
      document.body.removeChild(ta);
      return ok;
    } catch {
      return false;
    }
  }
}
