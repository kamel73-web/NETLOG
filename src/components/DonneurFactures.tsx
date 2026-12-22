import React, { useState } from "react";
import {
  type Invoice,
  type InvoiceLine,
  type PaymentMode,
  invoiceDisplayStatus,
  controlInvoiceLines,
  declareInvoicePayment,
} from "../lib/billing";
import FactureDocument from "./FactureDocument";

const money = (n: number) =>
  n.toLocaleString("fr-FR", {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  });

const dmy = (d?: string | null) =>
  d ? d.slice(0, 10).split("-").reverse().join("/") : "—";

const localDate = () => {
  const d = new Date();
  const y = d.getFullYear();
  const m = String(d.getMonth() + 1).padStart(2, "0");
  const day = String(d.getDate()).padStart(2, "0");
  return `${y}-${m}-${day}`;
};

const TONE: Record<string, string> = {
  paid: "bg-emerald-50 text-emerald-800 border-emerald-200",
  pending: "bg-amber-50 text-amber-800 border-amber-200",
  late: "bg-rose-50 text-rose-700 border-rose-200",
  cancelled: "bg-slate-100 text-slate-500 border-slate-200",
};

type Filter = "toutes" | "attente" | "retard" | "payees";

const FILTERS: { key: Filter; label: string }[] = [
  { key: "toutes", label: "Toutes" },
  { key: "attente", label: "En attente" },
  { key: "retard", label: "En retard" },
  { key: "payees", label: "Payées" },
];

type LineControl = "conforme" | "ecart" | "";

const PAYMENT_MODES: { value: PaymentMode; label: string }[] = [
  { value: "especes", label: "Espèces" },
  { value: "cheque", label: "Chèque" },
  { value: "virement", label: "Virement bancaire" },
  { value: "traite", label: "Traite" },
];

type Props = {
  invoices: Invoice[];
  loading: boolean;
  onRefresh: () => Promise<void>;
  mois?: string; // "AAAA-MM" : n'affiche que les factures émises ce mois-là
  onClearMois?: () => void;
};

export default function DonneurFactures({
  invoices,
  loading,
  onRefresh,
  mois,
  onClearMois,
}: Props) {
  const [filter, setFilter] = useState<Filter>("toutes");
  const [view, setView] = useState<Invoice | null>(null);

  const [controlTarget, setControlTarget] = useState<Invoice | null>(null);
  const [lineControls, setLineControls] = useState<Record<number, LineControl>>({});
  const [lineNotes, setLineNotes] = useState<Record<number, string>>({});

  const [paymentTarget, setPaymentTarget] = useState<Invoice | null>(null);
  const [paymentMode, setPaymentMode] = useState<PaymentMode>("virement");
  const [paymentReference, setPaymentReference] = useState("");
  const [paymentDate, setPaymentDate] = useState(localDate());

  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");

  const live = invoices.filter((i) => i.status !== "annulee");

  const aPayer = live
    .filter((i) => i.status === "emise")
    .reduce((s, i) => s + i.montant_ttc, 0);

  const enRetard = live
    .filter((i) => invoiceDisplayStatus(i).tone === "late")
    .reduce((s, i) => s + i.montant_ttc, 0);

  const paye = live
    .filter((i) => i.status === "payee")
    .reduce((s, i) => s + i.montant_ttc, 0);

  const shown = invoices.filter((i) => {
    const tone = invoiceDisplayStatus(i).tone;
    if (mois && (i.status === "annulee" || i.date_emission.slice(0, 7) !== mois)) return false;
    if (filter === "attente") return tone === "pending";
    if (filter === "retard") return tone === "late";
    if (filter === "payees") return tone === "paid";
    return true;
  });

  const activeLines = (invoice: Invoice): InvoiceLine[] =>
    invoice.lines.filter((line) => line.active);

  const openControl = (invoice: Invoice) => {
    const controls: Record<number, LineControl> = {};
    const notes: Record<number, string> = {};

    for (const line of activeLines(invoice)) {
      controls[line.id] =
        line.controle === "conforme" || line.controle === "ecart"
          ? line.controle
          : "";
      notes[line.id] = line.controle_note ?? "";
    }

    setLineControls(controls);
    setLineNotes(notes);
    setControlTarget(invoice);
    setMessage("");
  };

  const saveControl = async () => {
    if (!controlTarget) return;

    const lines = activeLines(controlTarget);

    if (lines.length === 0) {
      setMessage("Cette facture ne contient aucune ligne active à contrôler.");
      return;
    }

    for (const line of lines) {
      const controle = lineControls[line.id];
      const note = (lineNotes[line.id] ?? "").trim();

      if (!controle) {
        setMessage("Veuillez contrôler toutes les lignes de la facture.");
        return;
      }

      if (controle === "ecart" && (note.length < 3 || note.length > 300)) {
        setMessage(
          `Le motif de l'écart pour la ligne ${line.id} doit contenir entre 3 et 300 caractères.`
        );
        return;
      }
    }

    setBusy(true);
    setMessage("");

    try {
      await controlInvoiceLines({
        invoiceId: controlTarget.id,
        lines: lines.map((line) => ({
          lineId: line.id,
          controle: lineControls[line.id] as "conforme" | "ecart",
          note: lineNotes[line.id]?.trim() || null,
        })),
      });

      await onRefresh();
      setControlTarget(null);
    } catch (err: any) {
      setMessage(err?.message ?? "Enregistrement du contrôle impossible.");
    } finally {
      setBusy(false);
    }
  };

  const openPayment = (invoice: Invoice) => {
    if (invoice.controle_statut !== "conforme") {
      setMessage("Le paiement ne peut être déclaré qu'après validation de toutes les lignes.");
      return;
    }

    if (invoice.paiement_declare_at) {
      setMessage("Un paiement a déjà été déclaré pour cette facture.");
      return;
    }

    setPaymentTarget(invoice);
    setPaymentMode("virement");
    setPaymentReference("");
    setPaymentDate(localDate());
    setMessage("");
  };

  const submitPayment = async () => {
    if (!paymentTarget) return;

    if (!paymentDate || paymentDate > localDate()) {
      setMessage("La date du paiement est obligatoire et ne peut pas être future.");
      return;
    }

    setBusy(true);
    setMessage("");

    try {
      await declareInvoicePayment({
        invoiceId: paymentTarget.id,
        mode: paymentMode,
        reference: paymentReference,
        paidOn: paymentDate,
      });

      await onRefresh();
      setPaymentTarget(null);
    } catch (err: any) {
      setMessage(err?.message ?? "Déclaration du paiement impossible.");
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="space-y-6">
      <div>
        <h2 className="text-base font-black text-slate-900 uppercase tracking-wide">
          Factures reçues
        </h2>
        <p className="text-[11px] text-slate-500">
          Les factures sont émises par les transporteurs en leur propre nom.
          Vérifiez les prestations avant de déclarer leur règlement.
          Le paiement s'effectue directement auprès du transporteur, hors NETLOG.
        </p>
      </div>

      <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
        <div className="bg-white border border-slate-100 rounded-2xl p-4">
          <span className="text-[10px] uppercase font-bold text-slate-400 block">
            À payer (TTC)
          </span>
          <span className="text-lg font-black font-mono text-slate-900">
            {money(aPayer)} DA
          </span>
        </div>

        <div className="bg-white border border-slate-100 rounded-2xl p-4">
          <span className="text-[10px] uppercase font-bold text-rose-500 block">
            Dont en retard
          </span>
          <span className="text-lg font-black font-mono text-rose-600">
            {money(enRetard)} DA
          </span>
        </div>

        <div className="bg-white border border-slate-100 rounded-2xl p-4">
          <span className="text-[10px] uppercase font-bold text-emerald-600 block">
            Payé
          </span>
          <span className="text-lg font-black font-mono text-emerald-700">
            {money(paye)} DA
          </span>
        </div>
      </div>

      {mois && (
        <button
          type="button"
          onClick={onClearMois}
          className="px-3 py-1.5 rounded-lg border border-emerald-200 bg-emerald-50 text-emerald-800 text-xs font-bold cursor-pointer"
        >
          Factures du mois en cours · Tout afficher ×
        </button>
      )}

      <div className="flex gap-1 bg-slate-100 p-1 rounded-xl w-fit text-xs font-bold">
        {FILTERS.map((f) => (
          <button
            key={f.key}
            onClick={() => setFilter(f.key)}
            className={`px-3 py-1.5 rounded-lg cursor-pointer ${
              filter === f.key
                ? "bg-slate-900 text-white"
                : "text-slate-500"
            }`}
          >
            {f.label}
          </button>
        ))}
      </div>

      <div className="bg-white border border-slate-100 rounded-3xl p-5">
        {loading ? (
          <p className="text-xs text-slate-500">Chargement…</p>
        ) : shown.length === 0 ? (
          <p className="text-xs text-slate-500">Aucune facture.</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-xs text-left">
              <thead>
                <tr className="text-[10px] uppercase text-slate-400">
                  <th className="p-2">N°</th>
                  <th className="p-2">Date</th>
                  <th className="p-2">Émetteur</th>
                  <th className="p-2 text-right">Missions</th>
                  <th className="p-2 text-right">Total TTC</th>
                  <th className="p-2">Échéance</th>
                  <th className="p-2">Statut</th>
                  <th className="p-2">Contrôle</th>
                  <th className="p-2">Action</th>
                </tr>
              </thead>

              <tbody className="divide-y divide-slate-50">
                {shown.map((inv) => {
                  const st = invoiceDisplayStatus(inv);
                  const declared = Boolean(inv.paiement_declare_at);
                  const disputed = Boolean(inv.paiement_conteste_at);

                  return (
                    <tr key={inv.id}>
                      <td className="p-2 font-mono font-bold">{inv.numero}</td>
                      <td className="p-2">{dmy(inv.date_emission)}</td>
                      <td className="p-2">{inv.emetteur?.raison_sociale}</td>
                      <td className="p-2 text-right">
                        {activeLines(inv).length}
                      </td>
                      <td className="p-2 text-right font-mono font-bold">
                        {money(inv.montant_ttc)} DA
                      </td>
                      <td className="p-2">
                        {inv.date_echeance ? dmy(inv.date_echeance) : "Comptant"}
                      </td>
                      <td className="p-2">
                        <span
                          className={`border px-2 py-0.5 rounded-full text-[10px] font-black ${TONE[st.tone]}`}
                        >
                          {st.label}
                        </span>
                      </td>
                      <td className="p-2">
                        <span className="text-[10px] font-bold">
                          {inv.controle_statut === "conforme"
                            ? "Conforme"
                            : inv.controle_statut === "ecart"
                              ? "Écart"
                              : inv.controle_statut === "partiel"
                                ? "Partiel"
                                : "À contrôler"}
                        </span>
                      </td>
                      <td className="p-2">
                        <div className="flex flex-wrap gap-1">
                          <button
                            onClick={() => setView(inv)}
                            className="px-2 py-1 border border-slate-200 rounded-lg font-bold cursor-pointer"
                          >
                            Voir
                          </button>

                          {inv.status === "emise" && !declared && (
                            <>
                              <button
                                onClick={() => openControl(inv)}
                                className="px-2 py-1 bg-slate-800 text-white rounded-lg font-bold cursor-pointer"
                              >
                                Contrôler
                              </button>

                              <button
                                disabled={inv.controle_statut !== "conforme"}
                                onClick={() => openPayment(inv)}
                                className="px-2 py-1 bg-emerald-600 text-white rounded-lg font-bold cursor-pointer disabled:opacity-40 disabled:cursor-not-allowed"
                              >
                                Déclarer paiement
                              </button>
                            </>
                          )}

                          {declared && !inv.paiement_confirme_at && !disputed && (
                            <span className="text-[10px] text-amber-700 font-bold">
                              Paiement déclaré — confirmation attendue
                            </span>
                          )}

                          {disputed && (
                            <span className="text-[10px] text-rose-700 font-bold">
                              Paiement contesté
                            </span>
                          )}

                          {inv.paiement_confirme_at && (
                            <span className="text-[10px] text-emerald-700 font-bold">
                              Réception confirmée
                            </span>
                          )}
                        </div>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {message && (
        <div
          role="alert"
          className="rounded-xl border border-rose-200 bg-rose-50 p-3 text-xs text-rose-700"
        >
          {message}
        </div>
      )}

      {controlTarget && (
        <div className="fixed inset-0 z-50 bg-slate-900/60 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl p-6 w-full max-w-3xl max-h-[90vh] overflow-y-auto space-y-4">
            <div>
              <h3 className="text-base font-black text-slate-900">
                Contrôle de la facture n° {controlTarget.numero}
              </h3>
              <p className="text-xs text-slate-500 mt-1">
                Vérifiez chaque prestation. Tout écart doit être justifié.
              </p>
            </div>

            <div className="space-y-3">
              {activeLines(controlTarget).map((line) => (
                <div
                  key={line.id}
                  className="border border-slate-200 rounded-xl p-3 space-y-2"
                >
                  <div className="flex flex-wrap justify-between gap-2">
                    <div>
                      <p className="text-xs font-bold text-slate-900">
                        {line.designation || `Prestation ${line.id}`}
                      </p>
                      <p className="text-[10px] text-slate-500">
                        Mission {line.mission_id} — Prestation : {dmy(line.date_prestation)}
                      </p>
                    </div>
                    <p className="text-xs font-black font-mono">
                      {money(line.montant_ht)} DA HT
                    </p>
                  </div>

                  <select
                    value={lineControls[line.id] ?? ""}
                    disabled={busy}
                    onChange={(e) =>
                      setLineControls((prev) => ({
                        ...prev,
                        [line.id]: e.target.value as LineControl,
                      }))
                    }
                    className="w-full border border-slate-200 rounded-lg p-2 text-xs"
                  >
                    <option value="">Sélectionner le résultat du contrôle</option>
                    <option value="conforme">Prestation conforme</option>
                    <option value="ecart">Écart constaté</option>
                  </select>

                  {lineControls[line.id] === "ecart" && (
                    <div>
                      <label className="block text-[10px] font-bold text-rose-700 mb-1">
                        Justification de l'écart *
                      </label>
                      <textarea
                        rows={2}
                        maxLength={300}
                        disabled={busy}
                        value={lineNotes[line.id] ?? ""}
                        onChange={(e) =>
                          setLineNotes((prev) => ({
                            ...prev,
                            [line.id]: e.target.value,
                          }))
                        }
                        className="w-full border border-rose-200 rounded-lg p-2 text-xs"
                        placeholder="Décrivez précisément l'écart constaté..."
                      />
                      <p className="text-[10px] text-slate-400 text-right">
                        {(lineNotes[line.id] ?? "").trim().length}/300
                      </p>
                    </div>
                  )}

                  {line.controle_at && (
                    <p className="text-[10px] text-slate-400">
                      Dernier contrôle : {dmy(line.controle_at)}
                    </p>
                  )}
                </div>
              ))}
            </div>

            {message && (
              <p role="alert" className="text-xs text-rose-600">
                {message}
              </p>
            )}

            <div className="flex flex-wrap justify-end gap-2">
              <button
                disabled={busy}
                onClick={() => {
                  setControlTarget(null);
                  setMessage("");
                }}
                className="px-4 py-2 bg-slate-100 text-slate-700 text-xs font-bold rounded-xl disabled:opacity-50"
              >
                Fermer
              </button>

              <button
                disabled={busy || activeLines(controlTarget).length === 0}
                onClick={() => void saveControl()}
                className="px-4 py-2 bg-slate-900 text-white text-xs font-bold rounded-xl disabled:opacity-50"
              >
                {busy ? "Enregistrement…" : "Enregistrer le contrôle"}
              </button>
            </div>
          </div>
        </div>
      )}

      {paymentTarget && (
        <div className="fixed inset-0 z-50 bg-slate-900/60 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl p-6 w-full max-w-md space-y-4">
            <div>
              <h3 className="text-sm font-black text-slate-900">
                Déclaration du paiement — facture n° {paymentTarget.numero}
              </h3>
              <p className="text-xs text-slate-500 mt-1">
                Montant : {money(paymentTarget.montant_ttc)} DA TTC.
                Cette déclaration ne constitue pas une confirmation de réception
                par le transporteur.
              </p>
            </div>

            <div>
              <label className="block text-xs font-bold mb-1">
                Mode de paiement *
              </label>
              <select
                value={paymentMode}
                disabled={busy}
                onChange={(e) =>
                  setPaymentMode(e.target.value as PaymentMode)
                }
                className="w-full border border-slate-200 rounded-xl p-3 text-xs"
              >
                {PAYMENT_MODES.map((mode) => (
                  <option key={mode.value} value={mode.value}>
                    {mode.label}
                  </option>
                ))}
              </select>
            </div>

            <div>
              <label className="block text-xs font-bold mb-1">
                Référence du paiement
              </label>
              <input
                value={paymentReference}
                disabled={busy}
                maxLength={150}
                onChange={(e) => setPaymentReference(e.target.value)}
                placeholder="N° de chèque, référence de virement..."
                className="w-full border border-slate-200 rounded-xl p-3 text-xs"
              />
            </div>

            <div>
              <label className="block text-xs font-bold mb-1">
                Date effective du paiement *
              </label>
              <input
                type="date"
                value={paymentDate}
                max={localDate()}
                disabled={busy}
                onChange={(e) => setPaymentDate(e.target.value)}
                className="w-full border border-slate-200 rounded-xl p-3 text-xs"
              />
            </div>

            {message && (
              <p role="alert" className="text-xs text-rose-600">
                {message}
              </p>
            )}

            <div className="flex justify-end gap-2">
              <button
                disabled={busy}
                onClick={() => {
                  setPaymentTarget(null);
                  setMessage("");
                }}
                className="px-4 py-2 bg-slate-100 text-slate-700 text-xs font-bold rounded-xl"
              >
                Annuler
              </button>

              <button
                disabled={busy || !paymentDate || paymentDate > localDate()}
                onClick={() => void submitPayment()}
                className="px-4 py-2 bg-emerald-600 text-white text-xs font-bold rounded-xl disabled:opacity-50"
              >
                {busy ? "Enregistrement…" : "Confirmer la déclaration"}
              </button>
            </div>
          </div>
        </div>
      )}

      {view && (
        <FactureDocument invoice={view} onClose={() => setView(null)} />
      )}
    </div>
  );
}
