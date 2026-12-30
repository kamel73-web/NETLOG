import React, { useEffect, useRef, useState } from "react";
import {
  type ExternalCarrier,
  type ExternalCarrierInput,
  type InvitationLink,
  type Wilaya,
  EXTERNAL_PORTAL_READY,
  loadWilayas,
  listMyExternalCarriers,
  createExternalCarrier,
  updateExternalCarrier,
  getExternalInvitation,
  renewExternalInvitation,
  revokeExternalInvitation,
  removeExternalCarrier,
  buildShareMessage,
  whatsappUrl,
  mailtoUrl,
  canNativeShare,
  nativeShare,
  copyText,
} from "../lib/externalCarriers";

type Log = (msg: string, type: "success" | "info" | "warning" | "danger") => void;

const dmy = (d: string) => d.slice(0, 10).split("-").reverse().join("/");
const inputCls =
  "w-full px-3 py-2 border border-slate-200 rounded-xl text-xs focus:outline-none focus:border-[#1D9E75] bg-white text-slate-900";
const EMPTY: ExternalCarrierInput = { nom: "", telephone: "", email: "", wilaya: null, contact: "", observations: "" };

interface LinkView {
  carrier: Pick<ExternalCarrier, "id" | "nom" | "telephone" | "email">;
  link: InvitationLink | null;
  statut: "active" | "expiree" | "aucune";
}

function LinkDialog({
  view,
  ownerName,
  busy,
  onClose,
  onRenew,
  triggerSystemLog,
}: {
  view: LinkView;
  ownerName: string;
  busy: boolean;
  onClose: () => void;
  onRenew: () => void;
  triggerSystemLog: Log;
}) {
  const { carrier, link, statut } = view;
  const message = link ? buildShareMessage(ownerName, link) : "";

  const copy = async () => {
    if (!link) return;
    const ok = await copyText(link.url);
    triggerSystemLog(ok ? "Lien copié." : "Copie impossible : sélectionnez le lien et copiez-le.", ok ? "success" : "warning");
  };
  const share = async () => {
    try {
      await nativeShare(message);
    } catch (err: any) {
      if (err?.name !== "AbortError") triggerSystemLog("Partage impossible sur cet appareil.", "warning");
    }
  };

  return (
    <div className="fixed inset-0 flex items-center justify-center p-4 bg-slate-950/60" style={{ zIndex: 9000 }} role="dialog" aria-modal="true">
      <div className="bg-white rounded-3xl w-full max-w-md max-h-[90vh] overflow-y-auto p-6 space-y-3 text-xs">
        <div className="flex items-center justify-between">
          <h4 className="text-sm font-black text-slate-900">Lien de {carrier.nom}</h4>
          <button onClick={onClose} className="px-3 py-1.5 bg-slate-100 text-slate-700 font-bold rounded-lg cursor-pointer">
            Fermer
          </button>
        </div>

        {statut === "active" && link ? (
          <>
            <p className="text-slate-600">
              Lien personnel, valable jusqu'au <b>{dmy(link.expiresAt)}</b>. Il donne accès aux propositions adressées à ce
              transporteur : ne l'envoyez qu'à lui.
            </p>
            <input readOnly value={link.url} onFocus={(e) => e.currentTarget.select()} className={`${inputCls} font-mono text-[10px]`} />
            <div className="grid grid-cols-2 gap-2">
              <button onClick={copy} className="py-2.5 bg-slate-900 text-white rounded-xl font-bold cursor-pointer">
                📋 Copier le lien
              </button>
              <a
                href={whatsappUrl(carrier.telephone, message)}
                target="_blank"
                rel="noopener noreferrer"
                className="py-2.5 bg-[#25D366] text-white rounded-xl font-bold text-center cursor-pointer"
              >
                💬 WhatsApp
              </a>
              {canNativeShare() && (
                <button onClick={share} className="py-2.5 bg-sky-600 text-white rounded-xl font-bold cursor-pointer">
                  📤 Autre application
                </button>
              )}
              {carrier.email && (
                <a href={mailtoUrl(carrier.email, message)} className="py-2.5 bg-slate-100 text-slate-800 rounded-xl font-bold text-center cursor-pointer">
                  ✉️ E-mail
                </a>
              )}
            </div>
            {!carrier.telephone && (
              <p className="text-slate-500">Sans numéro enregistré, WhatsApp vous laissera choisir le destinataire.</p>
            )}
            {!EXTERNAL_PORTAL_READY && (
              <p className="bg-amber-50 border border-amber-200 text-amber-900 rounded-xl p-2.5">
                La page d'accès du transporteur (propositions, confirmations) sera activée à la prochaine étape. N'envoyez pas
                encore ce lien à un vrai transporteur.
              </p>
            )}
            <button
              disabled={busy}
              onClick={onRenew}
              className="w-full py-2 border border-slate-200 rounded-xl font-bold cursor-pointer disabled:opacity-50"
            >
              Générer un nouveau lien (l'ancien cessera de fonctionner)
            </button>
          </>
        ) : (
          <>
            <p className="text-slate-600">
              {statut === "expiree"
                ? "Le lien de ce transporteur a expiré."
                : "Ce transporteur n'a plus de lien actif."}{" "}
              Générez-en un nouveau pour pouvoir le lui envoyer.
            </p>
            <button
              disabled={busy}
              onClick={onRenew}
              className="w-full py-2.5 bg-[#1D9E75] text-white rounded-xl font-bold cursor-pointer disabled:opacity-50"
            >
              Générer un nouveau lien
            </button>
          </>
        )}
      </div>
    </div>
  );
}

export default function ExternalCarriersPanel({
  ownerName,
  triggerSystemLog,
  onChanged,
}: {
  ownerName: string;
  triggerSystemLog: Log;
  onChanged?: () => void;
}) {
  const logRef = useRef<Log>(triggerSystemLog);
  logRef.current = triggerSystemLog;

  const [carriers, setCarriers] = useState<ExternalCarrier[]>([]);
  const [wilayas, setWilayas] = useState<Wilaya[]>([]);
  const [busy, setBusy] = useState(false);
  const [formOpen, setFormOpen] = useState(false);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [form, setForm] = useState<ExternalCarrierInput>(EMPTY);
  const [formError, setFormError] = useState<string | null>(null);
  const [linkView, setLinkView] = useState<LinkView | null>(null);

  const refresh = async () => {
    try {
      setCarriers(await listMyExternalCarriers());
    } catch (err: any) {
      logRef.current(err?.message ?? "Chargement impossible.", "danger");
    }
  };

  useEffect(() => {
    void refresh();
    loadWilayas()
      .then(setWilayas)
      .catch(() => undefined);
  }, []);

  const run = async (fn: () => Promise<void>, ok?: string) => {
    setBusy(true);
    try {
      await fn();
      if (ok) logRef.current(ok, "success");
      await refresh();
      onChanged?.();
    } catch (err: any) {
      logRef.current(err?.message ?? "Opération impossible.", "danger");
    } finally {
      setBusy(false);
    }
  };

  const openNewForm = () => {
    setEditingId(null);
    setForm(EMPTY);
    setFormError(null);
    setFormOpen(true);
  };
  const openEditForm = (c: ExternalCarrier) => {
    setEditingId(c.id);
    setForm({
      nom: c.nom,
      telephone: c.telephone ?? "",
      email: c.email ?? "",
      wilaya: c.wilaya_code,
      contact: c.contact_nom ?? "",
      observations: c.observations ?? "",
    });
    setFormError(null);
    setFormOpen(true);
  };

  const submit = async () => {
    if (form.nom.trim().length < 2) {
      setFormError("Saisissez le nom ou la raison sociale du transporteur.");
      return;
    }
    if (form.telephone.trim() === "" && form.email.trim() === "") {
      setFormError("Renseignez au moins un numéro de téléphone ou une adresse e-mail.");
      return;
    }
    setFormError(null);
    setBusy(true);
    try {
      if (editingId) {
        await updateExternalCarrier(editingId, form);
        logRef.current("Fiche mise à jour.", "success");
        setFormOpen(false);
      } else {
        const created = await createExternalCarrier(form);
        logRef.current(`${form.nom.trim()} ajouté à votre liste.`, "success");
        setFormOpen(false);
        setLinkView({
          carrier: { id: created.id, nom: form.nom.trim(), telephone: form.telephone.trim() || null, email: form.email.trim() || null },
          link: created.link,
          statut: "active",
        });
      }
      await refresh();
      onChanged?.();
    } catch (err: any) {
      setFormError(err?.message ?? "Enregistrement impossible.");
    } finally {
      setBusy(false);
    }
  };

  const showLink = async (c: ExternalCarrier) => {
    setBusy(true);
    try {
      const inv = await getExternalInvitation(c.id);
      setLinkView({ carrier: c, link: inv.link, statut: inv.statut });
    } catch (err: any) {
      logRef.current(err?.message ?? "Lien indisponible.", "danger");
    } finally {
      setBusy(false);
    }
  };

  const renew = async (carrier: LinkView["carrier"], hadActive: boolean) => {
    if (hadActive && !window.confirm(`Générer un nouveau lien pour ${carrier.nom} ? L'ancien lien cessera de fonctionner.`)) return;
    setBusy(true);
    try {
      const link = await renewExternalInvitation(carrier.id);
      setLinkView({ carrier, link, statut: "active" });
      logRef.current("Nouveau lien généré.", "success");
      await refresh();
    } catch (err: any) {
      logRef.current(err?.message ?? "Génération impossible.", "danger");
    } finally {
      setBusy(false);
    }
  };

  const statutBadge = (c: ExternalCarrier) => {
    if (c.invitation_statut === "active" && c.invitation_expires_at)
      return <span className="font-bold text-emerald-700">Lien actif jusqu'au {dmy(c.invitation_expires_at)}</span>;
    if (c.invitation_statut === "expiree") return <span className="font-bold text-rose-600">Lien expiré</span>;
    return <span className="font-bold text-slate-500">Aucun lien actif</span>;
  };

  return (
    <div className="space-y-3">
      <p className="text-slate-500">
        Travaillez avec un transporteur qui n'est pas abonné à NETLOG. Il n'a pas de compte : vous lui envoyez un lien
        personnel pour répondre à vos propositions et confirmer les étapes de la mission.
      </p>

      {!formOpen && (
        <button onClick={openNewForm} className="w-full py-2.5 bg-[#1D9E75] text-white rounded-xl font-bold cursor-pointer">
          ➕ Ajouter un transporteur non abonné
        </button>
      )}

      {formOpen && (
        <div className="border border-slate-100 rounded-2xl p-3 space-y-2">
          <span className="text-[10px] font-black uppercase text-slate-800 block">
            {editingId ? "Modifier la fiche" : "Nouveau transporteur non abonné"}
          </span>
          <input className={inputCls} placeholder="Nom ou raison sociale *" maxLength={150} value={form.nom} onChange={(e) => setForm({ ...form, nom: e.target.value })} />
          <div className="grid grid-cols-2 gap-2">
            <input className={inputCls} placeholder="Téléphone (0550 12 34 56)" inputMode="tel" value={form.telephone} onChange={(e) => setForm({ ...form, telephone: e.target.value })} />
            <input className={inputCls} placeholder="Adresse e-mail" inputMode="email" value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} />
          </div>
          <p className="text-slate-500">Téléphone ou e-mail : au moins un des deux est obligatoire.</p>
          <div className="grid grid-cols-2 gap-2">
            <select className={inputCls} value={form.wilaya ?? ""} onChange={(e) => setForm({ ...form, wilaya: e.target.value === "" ? null : Number(e.target.value) })}>
              <option value="">Wilaya (facultatif)</option>
              {wilayas.map((w) => (
                <option key={w.code} value={w.code}>
                  {String(w.code).padStart(2, "0")} · {w.name}
                </option>
              ))}
            </select>
            <input className={inputCls} placeholder="Nom du contact (facultatif)" maxLength={100} value={form.contact} onChange={(e) => setForm({ ...form, contact: e.target.value })} />
          </div>
          <textarea className={inputCls} rows={2} maxLength={500} placeholder="Observations (facultatif)" value={form.observations} onChange={(e) => setForm({ ...form, observations: e.target.value })} />
          {formError && (
            <p role="alert" className="bg-rose-50 border border-rose-200 text-rose-800 rounded-xl p-2.5 font-bold">
              {formError}
            </p>
          )}
          <div className="flex gap-2">
            <button disabled={busy} onClick={submit} className="flex-1 py-2.5 bg-slate-900 text-white rounded-xl font-bold cursor-pointer disabled:opacity-50">
              {editingId ? "Enregistrer" : "Enregistrer et obtenir le lien"}
            </button>
            <button disabled={busy} onClick={() => setFormOpen(false)} className="px-4 py-2.5 border border-slate-200 rounded-xl font-bold cursor-pointer">
              Annuler
            </button>
          </div>
        </div>
      )}

      <div>
        <span className="text-[10px] font-black uppercase text-slate-800 block mb-1">Mes transporteurs non abonnés</span>
        {carriers.length === 0 ? (
          <p className="text-slate-500">Aucun transporteur non abonné pour le moment.</p>
        ) : (
          carriers.map((c) => (
            <div key={c.id} className="py-2 border-b border-slate-50 last:border-0 space-y-1">
              <div>
                <b className="text-slate-900">{c.nom}</b>
                {c.wilaya ? <span className="text-slate-500"> · {c.wilaya}</span> : null}
              </div>
              <div className="text-slate-500">
                {[c.telephone, c.email, c.contact_nom].filter(Boolean).join(" · ")}
                {" · "}ajouté le {dmy(c.created_at)}
              </div>
              <div>{statutBadge(c)}</div>
              <div className="text-slate-500">
                Propositions : {c.nb_propositions} · acceptées : {c.nb_acceptees} · en cours : {c.nb_en_cours} · terminées :{" "}
                {c.nb_terminees}
              </div>
              <div className="flex flex-wrap gap-2 pt-1">
                <button disabled={busy} onClick={() => showLink(c)} className="px-3 py-1.5 bg-slate-900 text-white rounded-lg font-bold cursor-pointer disabled:opacity-50">
                  🔗 Lien
                </button>
                <button disabled={busy} onClick={() => openEditForm(c)} className="px-3 py-1.5 border border-slate-200 rounded-lg font-bold cursor-pointer disabled:opacity-50">
                  Modifier
                </button>
                {c.invitation_statut === "active" && (
                  <button
                    disabled={busy}
                    onClick={() => {
                      if (!window.confirm(`Révoquer le lien de ${c.nom} ? Il ne pourra plus l'utiliser.`)) return;
                      void run(() => revokeExternalInvitation(c.id), "Lien révoqué.");
                    }}
                    className="px-3 py-1.5 border border-slate-200 rounded-lg font-bold cursor-pointer disabled:opacity-50"
                  >
                    Révoquer
                  </button>
                )}
                <button
                  disabled={busy}
                  onClick={() => {
                    if (!window.confirm(`Retirer ${c.nom} de votre liste ? Son lien cessera de fonctionner.`)) return;
                    void run(() => removeExternalCarrier(c.id), `${c.nom} retiré de votre liste.`);
                  }}
                  className="px-3 py-1.5 border border-rose-200 text-rose-700 rounded-lg font-bold cursor-pointer disabled:opacity-50"
                >
                  Retirer
                </button>
              </div>
            </div>
          ))
        )}
      </div>

      {linkView && (
        <LinkDialog
          view={linkView}
          ownerName={ownerName}
          busy={busy}
          onClose={() => setLinkView(null)}
          onRenew={() => void renew(linkView.carrier, linkView.statut === "active")}
          triggerSystemLog={triggerSystemLog}
        />
      )}
    </div>
  );
}
