from pathlib import Path

ROOT = Path.cwd()

# Garde-fous : ne jamais appliquer ce patch sur main ni écraser des fichiers sans sauvegarde.
import subprocess
branch = subprocess.run(
    ["git", "branch", "--show-current"], cwd=ROOT, text=True, capture_output=True, check=True
).stdout.strip()
if branch != "fix/restauration-facturation-ui":
    raise SystemExit(
        f"Branche active : {branch!r}. Basculez d'abord sur fix/restauration-facturation-ui."
    )

TARGETS = [
    ROOT / "src/lib/billing.ts",
    ROOT / "src/components/DonneurFactures.tsx",
    ROOT / "src/components/TransporteurFactures.tsx",
]
for target in TARGETS:
    if not target.is_file():
        raise SystemExit(f"Fichier introuvable : {target}")
    backup = target.with_name(target.name + ".bak-facturation-ui")
    if backup.exists():
        raise SystemExit(f"Sauvegarde déjà présente : {backup}. Ne pas l'écraser.")
    backup.write_bytes(target.read_bytes())

def replace_once(path: Path, old: str, new: str, label: str):
    text = path.read_text(encoding="utf-8")
    count = text.count(old)
    if count != 1:
        raise RuntimeError(f"{label}: motif attendu une fois, trouvé {count}. Arrêt sans remplacement pour ce motif.")
    path.write_text(text.replace(old, new, 1), encoding="utf-8")

billing = ROOT / "src/lib/billing.ts"
replace_once(billing,
'''  montant_ht: number;
  active: boolean;
}''',
'''  montant_ht: number;
  active: boolean;
  controle: "a_controler" | "conforme" | "ecart";
  controle_note: string | null;
  controle_par: string | null;
  controle_at: string | null;
}''', "InvoiceLine")
replace_once(billing,
'''  motif_annulation: string | null;
  created_at: string;
  lines: InvoiceLine[];
}''',
'''  motif_annulation: string | null;
  created_at: string;
  controle_statut: "a_controler" | "conforme" | "ecart";
  validation_mode: "globale" | "detaillee" | null;
  validation_at: string | null;
  validation_by: string | null;
  ecart_constate_at: string | null;
  ecart_constate_par: string | null;
  paiement_declare_at: string | null;
  paiement_declare_par: string | null;
  paiement_declare_date: string | null;
  paiement_declare_mode: PaymentMode | null;
  paiement_declare_reference: string | null;
  paiement_conteste_at: string | null;
  paiement_conteste_motif: string | null;
  paiement_confirme_at: string | null;
  lines: InvoiceLine[];
}''', "Invoice")
replace_once(billing,
'''      montant_ht: num(l.montant_ht),
      active: Boolean(l.active),
    }))''',
'''      montant_ht: num(l.montant_ht),
      active: Boolean(l.active),
      controle: l.controle ?? "a_controler",
      controle_note: l.controle_note ?? null,
      controle_par: l.controle_par ?? null,
      controle_at: l.controle_at ?? null,
    }))''', "normalizeInvoice.lines")
replace_once(billing,
'''    motif_annulation: raw.motif_annulation ?? null,
    created_at: raw.created_at,
    lines,
  };''',
'''    motif_annulation: raw.motif_annulation ?? null,
    created_at: raw.created_at,
    controle_statut: raw.controle_statut ?? "a_controler",
    validation_mode: raw.validation_mode ?? null,
    validation_at: raw.validation_at ?? null,
    validation_by: raw.validation_by ?? null,
    ecart_constate_at: raw.ecart_constate_at ?? null,
    ecart_constate_par: raw.ecart_constate_par ?? null,
    paiement_declare_at: raw.paiement_declare_at ?? null,
    paiement_declare_par: raw.paiement_declare_par ?? null,
    paiement_declare_date: raw.paiement_declare_date ?? null,
    paiement_declare_mode: raw.paiement_declare_mode ?? null,
    paiement_declare_reference: raw.paiement_declare_reference ?? null,
    paiement_conteste_at: raw.paiement_conteste_at ?? null,
    paiement_conteste_motif: raw.paiement_conteste_motif ?? null,
    paiement_confirme_at: raw.paiement_confirme_at ?? null,
    lines,
  };''', "normalizeInvoice.invoice")
replace_once(billing,
'''export async function markInvoicePaid(params: {
  invoiceId: number;
  mode: PaymentMode;
  reference?: string;
  paidOn?: string;
}): Promise<Invoice> {
  const { data, error } = await supabase.rpc("mark_invoice_paid", {
    p_invoice_id: params.invoiceId,
    p_mode: params.mode,
    p_reference: params.reference ?? null,
    p_paid_on: params.paidOn ?? new Date().toISOString().slice(0, 10),
  });
  if (error) throw new Error(error.message);
  return normalizeInvoice(data);
}''',
'''/** Validation globale par le donneur d'ordre ; les règles sont vérifiées côté serveur. */
export async function validateInvoiceGlobally(invoiceId: number): Promise<Invoice> {
  const { data, error } = await supabase.rpc("validate_invoice_globally", { p_invoice_id: invoiceId });
  if (error) throw new Error(error.message);
  return normalizeInvoice(data);
}

/** Contrôle détaillé des prestations ; les écarts enregistrés sont définitifs pour la facture. */
export async function controlInvoiceLines(params: {
  invoiceId: number;
  lines: Array<{ line_id: number; controle: "conforme" | "ecart"; note?: string | null }>;
}): Promise<Invoice> {
  const { data, error } = await supabase.rpc("control_invoice_lines", {
    p_invoice_id: params.invoiceId,
    p_lines: params.lines.map((line) => ({
      line_id: line.line_id,
      controle: line.controle,
      note: line.note?.trim() || null,
    })),
  });
  if (error) throw new Error(error.message);
  return normalizeInvoice(data);
}

/** Déclaration du paiement par le donneur d'ordre après règlement effectif. */
export async function declareInvoicePayment(params: {
  invoiceId: number;
  mode: PaymentMode;
  reference?: string;
  paidOn?: string;
}): Promise<Invoice> {
  const { data, error } = await supabase.rpc("declare_invoice_payment", {
    p_invoice_id: params.invoiceId,
    p_mode: params.mode,
    p_reference: params.reference?.trim() || null,
    p_paid_on: params.paidOn ?? new Date().toISOString().slice(0, 10),
  });
  if (error) throw new Error(error.message);
  return normalizeInvoice(data);
}

/** Confirmation par le transporteur de la réception effective du paiement. */
export async function confirmInvoicePayment(invoiceId: number): Promise<Invoice> {
  const { data, error } = await supabase.rpc("confirm_invoice_payment", { p_invoice_id: invoiceId });
  if (error) throw new Error(error.message);
  return normalizeInvoice(data);
}

/** Contestation par le transporteur d'une déclaration de paiement non reçue. */
export async function disputeInvoicePayment(params: { invoiceId: number; motif: string }): Promise<Invoice> {
  const { data, error } = await supabase.rpc("dispute_invoice_payment", {
    p_invoice_id: params.invoiceId,
    p_motif: params.motif.trim(),
  });
  if (error) throw new Error(error.message);
  return normalizeInvoice(data);
}''', "replace revoked markInvoicePaid")

donneur = r'''import React, { useState } from "react";
import {
  type Invoice,
  type InvoiceLine,
  type PaymentMode,
  controlInvoiceLines,
  declareInvoicePayment,
  invoiceDisplayStatus,
  validateInvoiceGlobally,
} from "../lib/billing";
import FactureDocument from "./FactureDocument";

const money = (n: number) => n.toLocaleString("fr-FR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const dmy = (d?: string | null) => (d ? d.slice(0, 10).split("-").reverse().join("/") : "—");
type Filter = "toutes" | "attente" | "retard" | "payees";
const FILTERS: { key: Filter; label: string }[] = [
  { key: "toutes", label: "Toutes" }, { key: "attente", label: "En attente" },
  { key: "retard", label: "En retard" }, { key: "payees", label: "Payées" },
];
const MODES: { value: PaymentMode; label: string }[] = [
  { value: "virement", label: "Virement" }, { value: "cheque", label: "Chèque" },
  { value: "especes", label: "Espèces" }, { value: "traite", label: "Traite" },
];
const inputCls = "w-full px-3 py-2 border border-slate-200 rounded-xl text-xs focus:outline-none focus:border-[#1D9E75] bg-white text-slate-900";
const labelCls = "text-[10px] uppercase font-bold text-slate-500 block mb-1";
type DraftLine = { controle: "" | "conforme" | "ecart"; note: string };

export default function DonneurFactures({ invoices, loading, onRefresh }: {
  invoices: Invoice[]; loading: boolean; onRefresh?: () => Promise<void>;
}) {
  const [filter, setFilter] = useState<Filter>("toutes");
  const [view, setView] = useState<Invoice | null>(null);
  const [controlTarget, setControlTarget] = useState<Invoice | null>(null);
  const [drafts, setDrafts] = useState<Record<number, DraftLine>>({});
  const [paymentTarget, setPaymentTarget] = useState<Invoice | null>(null);
  const [paymentMode, setPaymentMode] = useState<PaymentMode>("virement");
  const [paymentReference, setPaymentReference] = useState("");
  const [paymentDate, setPaymentDate] = useState(new Date().toISOString().slice(0, 10));
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const live = invoices.filter((i) => i.status !== "annulee");
  const aPayer = live.filter((i) => i.status === "emise").reduce((s, i) => s + i.montant_ttc, 0);
  const enRetard = live.filter((i) => invoiceDisplayStatus(i).tone === "late").reduce((s, i) => s + i.montant_ttc, 0);
  const paye = live.filter((i) => i.status === "payee").reduce((s, i) => s + i.montant_ttc, 0);
  const shown = invoices.filter((i) => {
    const tone = invoiceDisplayStatus(i).tone;
    if (filter === "attente") return tone === "pending";
    if (filter === "retard") return tone === "late";
    if (filter === "payees") return tone === "paid";
    return true;
  });

  const hasDiscrepancy = (inv: Invoice) => Boolean(inv.ecart_constate_at) || inv.lines.some((l) => l.controle === "ecart");
  const statusControl = (inv: Invoice) => {
    if (inv.controle_statut === "conforme") return inv.validation_mode === "globale" ? "Validée globalement" : "Contrôle détaillé conforme";
    if (inv.controle_statut === "ecart" || hasDiscrepancy(inv)) return "Écart constaté";
    const active = inv.lines.filter((l) => l.active);
    const done = active.filter((l) => l.controle === "conforme").length;
    return done ? `Contrôle partiel (${done}/${active.length})` : "À contrôler";
  };

  const openControl = (inv: Invoice) => {
    const initial: Record<number, DraftLine> = {};
    inv.lines.filter((l) => l.active).forEach((l) => {
      initial[l.id] = { controle: l.controle === "conforme" || l.controle === "ecart" ? l.controle : "", note: l.controle_note ?? "" };
    });
    setDrafts(initial); setControlTarget(inv); setError("");
  };

  const saveControl = async () => {
    if (!controlTarget) return;
    const payload: Array<{ line_id: number; controle: "conforme" | "ecart"; note?: string | null }> = [];
    for (const line of controlTarget.lines.filter((l) => l.active)) {
      const d = drafts[line.id];
      if (!d?.controle) { setError("Chaque prestation active doit être contrôlée."); return; }
      if (d.controle === "ecart" && d.note.trim().length < 3) {
        setError(`Justifiez l'écart de la prestation « ${line.designation || `#${line.id}`} » (3 caractères minimum).`); return;
      }
      payload.push({ line_id: line.id, controle: d.controle, note: d.note.trim() || null });
    }
    setBusy(true); setError("");
    try { await controlInvoiceLines({ invoiceId: controlTarget.id, lines: payload }); setControlTarget(null); await onRefresh?.(); }
    catch (e: any) { setError(e?.message ?? "Le contrôle a échoué."); }
    finally { setBusy(false); }
  };

  const validateGlobal = async (inv: Invoice) => {
    if (!window.confirm(`Valider globalement la facture n° ${inv.numero} sans contrôle détaillé des lignes ?`)) return;
    setBusy(true); setError("");
    try { await validateInvoiceGlobally(inv.id); await onRefresh?.(); }
    catch (e: any) { setError(e?.message ?? "La validation globale a échoué."); }
    finally { setBusy(false); }
  };

  const declarePayment = async () => {
    if (!paymentTarget) return;
    if (!paymentDate) { setError("Indiquez la date effective du règlement."); return; }
    setBusy(true); setError("");
    try {
      await declareInvoicePayment({ invoiceId: paymentTarget.id, mode: paymentMode, reference: paymentReference, paidOn: paymentDate });
      setPaymentTarget(null); setPaymentReference(""); await onRefresh?.();
    } catch (e: any) { setError(e?.message ?? "La déclaration du paiement a échoué."); }
    finally { setBusy(false); }
  };

  return <div className="space-y-6">
    <div>
      <h2 className="text-base font-black text-slate-900 uppercase tracking-wide">Factures reçues</h2>
      <p className="text-[11px] text-slate-500">Contrôlez les prestations ligne par ligne ou validez globalement la facture. Après règlement effectif, déclarez le paiement ; le transporteur devra en confirmer la réception.</p>
    </div>
    {error && <div role="alert" className="rounded-xl border border-rose-200 bg-rose-50 p-3 text-xs text-rose-800">{error}</div>}
    <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
      <div className="bg-white border border-slate-100 rounded-2xl p-4"><span className="text-[10px] uppercase font-bold text-slate-400 block">À payer (TTC)</span><span className="text-lg font-black font-mono text-slate-900">{money(aPayer)} DA</span></div>
      <div className="bg-white border border-slate-100 rounded-2xl p-4"><span className="text-[10px] uppercase font-bold text-rose-500 block">Dont en retard</span><span className="text-lg font-black font-mono text-rose-600">{money(enRetard)} DA</span></div>
      <div className="bg-white border border-slate-100 rounded-2xl p-4"><span className="text-[10px] uppercase font-bold text-emerald-600 block">Payé</span><span className="text-lg font-black font-mono text-emerald-700">{money(paye)} DA</span></div>
    </div>
    <div className="flex flex-wrap gap-1 bg-slate-100 p-1 rounded-xl w-fit text-xs font-bold">
      {FILTERS.map((f) => <button key={f.key} onClick={() => setFilter(f.key)} className={`px-3 py-1.5 rounded-lg cursor-pointer ${filter === f.key ? "bg-slate-900 text-white" : "text-slate-500"}`}>{f.label}</button>)}
    </div>
    <div className="bg-white border border-slate-100 rounded-3xl p-5">
      {loading ? <p className="text-xs text-slate-500">Chargement…</p> : shown.length === 0 ? <p className="text-xs text-slate-500">Aucune facture.</p> : <div className="overflow-x-auto">
        <table className="w-full text-xs text-left"><thead><tr className="text-[10px] uppercase text-slate-400">
          <th className="p-2">N°</th><th className="p-2">Date</th><th className="p-2">Émetteur</th><th className="p-2 text-right">Missions</th><th className="p-2 text-right">Total TTC</th><th className="p-2">Échéance</th><th className="p-2">Contrôle</th><th className="p-2">Paiement</th><th className="p-2"></th>
        </tr></thead><tbody className="divide-y divide-slate-50">
          {shown.map((inv) => {
            const st = invoiceDisplayStatus(inv), blocked = hasDiscrepancy(inv);
            const canControl = inv.status === "emise" && !inv.validation_at && !inv.paiement_declare_at && !blocked;
            const canDeclare = inv.status === "emise" && inv.controle_statut === "conforme" && Boolean(inv.validation_mode) && !inv.paiement_declare_at && !inv.paiement_conteste_at;
            const payState = inv.paiement_confirme_at ? "Réception confirmée" : inv.paiement_conteste_at ? "Paiement contesté" : inv.paiement_declare_at ? "Confirmation attendue" : "Non déclaré";
            return <tr key={inv.id}>
              <td className="p-2 font-mono font-bold">{inv.numero}</td><td className="p-2">{dmy(inv.date_emission)}</td><td className="p-2">{inv.emetteur?.raison_sociale}</td>
              <td className="p-2 text-right">{inv.lines.length}</td><td className="p-2 text-right font-mono font-bold">{money(inv.montant_ttc)} DA</td><td className="p-2">{inv.date_echeance ? dmy(inv.date_echeance) : "Comptant"}</td>
              <td className="p-2"><span className={`inline-block rounded-full px-2 py-1 text-[10px] font-bold ${inv.controle_statut === "conforme" ? "bg-emerald-50 text-emerald-700" : blocked ? "bg-rose-50 text-rose-700" : "bg-amber-50 text-amber-700"}`}>{statusControl(inv)}</span></td>
              <td className="p-2 text-[10px]">{payState}</td>
              <td className="p-2 text-right whitespace-nowrap space-x-1">
                <button onClick={() => setView(inv)} className="px-2 py-1 border border-slate-200 rounded-lg font-bold cursor-pointer">Voir</button>
                {canControl && <button onClick={() => openControl(inv)} className="px-2 py-1 border border-slate-300 rounded-lg font-bold cursor-pointer">Contrôler</button>}
                {canControl && <button disabled={busy} onClick={() => void validateGlobal(inv)} className="px-2 py-1 bg-emerald-600 text-white rounded-lg font-bold cursor-pointer disabled:opacity-50">Valider globalement</button>}
                {canDeclare && <button onClick={() => { setPaymentTarget(inv); setPaymentMode(inv.mode_reglement_prevu); setPaymentDate(new Date().toISOString().slice(0, 10)); setError(""); }} className="px-2 py-1 bg-[#1D9E75] text-white rounded-lg font-bold cursor-pointer">Déclarer paiement</button>}
              </td>
            </tr>;
          })}
        </tbody></table>
      </div>}
    </div>

    {controlTarget && <div className="fixed inset-0 z-50 bg-slate-900/60 flex items-center justify-center p-4">
      <div className="bg-white rounded-3xl p-5 w-full max-w-3xl max-h-[90vh] overflow-y-auto space-y-4">
        <div><h3 className="text-sm font-black text-slate-900">Contrôle de la facture n° {controlTarget.numero}</h3><p className="text-xs text-slate-500">Chaque prestation active doit être contrôlée. Un écart enregistré est définitif pour cette facture.</p></div>
        {controlTarget.lines.filter((l) => l.active).map((line: InvoiceLine) => {
          const draft = drafts[line.id] ?? { controle: "", note: "" };
          return <div key={line.id} className="border border-slate-200 rounded-xl p-3 space-y-2">
            <div className="flex flex-wrap justify-between gap-2 text-xs"><b>{line.designation || `Prestation ${line.id}`}</b><span className="text-slate-500">Mission #{line.mission_id} · {dmy(line.date_prestation)} · {money(line.montant_ht)} DA HT</span></div>
            <select className={inputCls} value={draft.controle} onChange={(e) => setDrafts((old) => ({ ...old, [line.id]: { ...draft, controle: e.target.value as DraftLine["controle"] } }))}>
              <option value="">Choisir le résultat du contrôle</option><option value="conforme">Prestation conforme</option><option value="ecart">Écart constaté</option>
            </select>
            {draft.controle === "ecart" && <div><label className={labelCls}>Justification de l'écart *</label><textarea className={inputCls} rows={2} maxLength={300} value={draft.note} placeholder="Décrivez précisément l'écart constaté…" onChange={(e) => setDrafts((old) => ({ ...old, [line.id]: { ...draft, note: e.target.value } }))} /></div>}
            {line.controle_at && <p className="text-[10px] text-slate-400">Dernier contrôle : {new Date(line.controle_at).toLocaleString("fr-FR")}</p>}
          </div>;
        })}
        {error && <p role="alert" className="text-xs text-rose-700">{error}</p>}
        <div className="flex justify-end gap-2"><button disabled={busy} onClick={() => setControlTarget(null)} className="px-4 py-2 bg-slate-100 text-slate-700 text-xs font-bold rounded-xl">Annuler</button><button disabled={busy} onClick={() => void saveControl()} className="px-4 py-2 bg-[#1D9E75] text-white text-xs font-bold rounded-xl disabled:opacity-50">{busy ? "Enregistrement…" : "Enregistrer le contrôle"}</button></div>
      </div>
    </div>}

    {paymentTarget && <div className="fixed inset-0 z-50 bg-slate-900/60 flex items-center justify-center p-4">
      <div className="bg-white rounded-3xl p-6 w-full max-w-md space-y-4">
        <h3 className="text-sm font-black text-slate-900">Déclarer le paiement — facture n° {paymentTarget.numero}</h3>
        <p className="text-xs text-slate-500">Montant : {money(paymentTarget.montant_ttc)} DA. À utiliser uniquement après règlement effectif au transporteur.</p>
        <div><label className={labelCls}>Mode de règlement utilisé</label><select className={inputCls} value={paymentMode} onChange={(e) => setPaymentMode(e.target.value as PaymentMode)}>{MODES.map((m) => <option key={m.value} value={m.value}>{m.label}</option>)}</select></div>
        <div><label className={labelCls}>Référence du règlement (facultatif)</label><input className={inputCls} value={paymentReference} onChange={(e) => setPaymentReference(e.target.value)} maxLength={120} /></div>
        <div><label className={labelCls}>Date effective du règlement</label><input type="date" className={inputCls} value={paymentDate} onChange={(e) => setPaymentDate(e.target.value)} /></div>
        {error && <p role="alert" className="text-xs text-rose-700">{error}</p>}
        <div className="flex justify-end gap-2"><button disabled={busy} onClick={() => setPaymentTarget(null)} className="px-4 py-2 bg-slate-100 text-slate-700 text-xs font-bold rounded-xl">Annuler</button><button disabled={busy} onClick={() => void declarePayment()} className="px-4 py-2 bg-[#1D9E75] text-white text-xs font-bold rounded-xl disabled:opacity-50">{busy ? "Envoi…" : "Confirmer la déclaration"}</button></div>
      </div>
    </div>}
    {view && <FactureDocument invoice={view} onClose={() => setView(null)} />}
  </div>;
}
'''
(ROOT / "src/components/DonneurFactures.tsx").write_text(donneur, encoding="utf-8")

transporteur = ROOT / "src/components/TransporteurFactures.tsx"
replace_once(transporteur,
'''  loadMyInvoices,
  markInvoicePaid,
  saveBillingProfile,''',
'''  loadMyInvoices,
  confirmInvoicePayment,
  disputeInvoicePayment,
  saveBillingProfile,''', "Transporteur imports")
replace_once(transporteur,
'''  const [payTarget, setPayTarget] = useState<Invoice | null>(null);
  const [payMode, setPayMode] = useState<PaymentMode>("virement");
  const [payRef, setPayRef] = useState("");
  const [payDate, setPayDate] = useState(new Date().toISOString().slice(0, 10));''',
'''  const [paymentActionTarget, setPaymentActionTarget] = useState<Invoice | null>(null);
  const [disputeMotif, setDisputeMotif] = useState("");
  const [paymentAction, setPaymentAction] = useState<"confirm" | "dispute">("confirm");''', "Transporteur payment state")
replace_once(transporteur,
'''  const confirmPay = async () => {
    if (!payTarget) return;
    setBusy(true);
    try {
      await markInvoicePaid({ invoiceId: payTarget.id, mode: payMode, reference: payRef, paidOn: payDate });
      log(`Règlement de la facture n° ${payTarget.numero} enregistré.`, "success");
      setPayTarget(null);
      setPayRef("");
      await refresh();
    } catch (err: any) {
      log(err?.message ?? "Enregistrement impossible.", "danger");
    } finally {
      setBusy(false);
    }
  };''',
'''  const submitPaymentAction = async () => {
    if (!paymentActionTarget) return;
    if (paymentAction === "dispute" && disputeMotif.trim().length < 3) {
      log("Le motif de contestation doit comporter au moins 3 caractères.", "warning");
      return;
    }
    setBusy(true);
    try {
      if (paymentAction === "confirm") {
        await confirmInvoicePayment(paymentActionTarget.id);
        log(`Réception du paiement de la facture n° ${paymentActionTarget.numero} confirmée.`, "success");
      } else {
        await disputeInvoicePayment({ invoiceId: paymentActionTarget.id, motif: disputeMotif });
        log(`Déclaration de paiement de la facture n° ${paymentActionTarget.numero} contestée.`, "warning");
      }
      setPaymentActionTarget(null);
      setDisputeMotif("");
      await refresh();
    } catch (err: any) {
      log(err?.message ?? "Opération impossible.", "danger");
    } finally {
      setBusy(false);
    }
  };''', "Transporteur payment handler")
replace_once(transporteur,
'''          Vos factures sont émises en votre nom. Le donneur d'ordre les consulte ; vous enregistrez les règlements reçus.''',
'''          Vos factures sont émises en votre nom. Le donneur d'ordre déclare le paiement après règlement ; vous confirmez sa réception ou contestez la déclaration.''', "Transporteur intro")
replace_once(transporteur,
'''                          {inv.status === "emise" && (
                            <button
                              onClick={() => {
                                setPayTarget(inv);
                                setPayMode(inv.mode_reglement_prevu);
                              }}
                              className="ml-1 px-2 py-1 bg-emerald-600 text-white rounded-lg font-bold cursor-pointer"
                            >
                              Encaisser
                            </button>
                          )}''',
'''                          {inv.paiement_declare_at && !inv.paiement_confirme_at && !inv.paiement_conteste_at && (
                            <>
                              <button onClick={() => { setPaymentActionTarget(inv); setPaymentAction("confirm"); setDisputeMotif(""); }}
                                className="ml-1 px-2 py-1 bg-emerald-600 text-white rounded-lg font-bold cursor-pointer">Confirmer réception</button>
                              <button onClick={() => { setPaymentActionTarget(inv); setPaymentAction("dispute"); setDisputeMotif(""); }}
                                className="ml-1 px-2 py-1 bg-rose-600 text-white rounded-lg font-bold cursor-pointer">Contester</button>
                            </>
                          )}
                          {inv.paiement_confirme_at && <span className="ml-1 text-[10px] font-bold text-emerald-700">Réception confirmée</span>}
                          {inv.paiement_conteste_at && <span className="ml-1 text-[10px] font-bold text-rose-700">Paiement contesté</span>}''', "Transporteur invoice actions")
replace_once(transporteur,
'''      {payTarget && (
        <div className="fixed inset-0 z-50 bg-slate-900/60 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl p-6 w-full max-w-md space-y-4">
            <h3 className="text-sm font-black text-slate-900">Règlement de la facture n° {payTarget.numero}</h3>
            <p className="text-xs text-slate-500">Montant : {money(payTarget.montant_ttc)} DA — à enregistrer une fois le paiement réellement reçu.</p>
            <div>
              <label className={labelCls}>Mode de règlement reçu</label>
              <select className={inputCls} value={payMode} onChange={(e) => setPayMode(e.target.value as PaymentMode)}>
                {MODES.map((m) => (
                  <option key={m.value} value={m.value}>{m.label}</option>
                ))}
              </select>
            </div>
            <div>
              <label className={labelCls}>Référence (n° de chèque, de virement, de traite)</label>
              <input className={inputCls} value={payRef} onChange={(e) => setPayRef(e.target.value)} />
            </div>
            <div>
              <label className={labelCls}>Date de réception</label>
              <input type="date" className={inputCls} value={payDate} onChange={(e) => setPayDate(e.target.value)} />
            </div>
            <div className="flex gap-2 justify-end">
              <button onClick={() => setPayTarget(null)} className="px-4 py-2 bg-slate-100 text-slate-700 text-xs font-bold rounded-xl cursor-pointer">
                Annuler
              </button>
              <button disabled={busy} onClick={confirmPay} className="px-4 py-2 bg-emerald-600 text-white text-xs font-bold rounded-xl cursor-pointer disabled:opacity-50">
                Enregistrer le règlement
              </button>
            </div>
          </div>
        </div>
      )}''',
'''      {paymentActionTarget && (
        <div className="fixed inset-0 z-50 bg-slate-900/60 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl p-6 w-full max-w-md space-y-4">
            <h3 className="text-sm font-black text-slate-900">
              {paymentAction === "confirm" ? "Confirmer la réception" : "Contester le paiement"} — facture n° {paymentActionTarget.numero}
            </h3>
            <p className="text-xs text-slate-500">
              Montant déclaré : {money(paymentActionTarget.montant_ttc)} DA.
              {paymentAction === "confirm"
                ? " Confirmez uniquement si les fonds ont effectivement été reçus."
                : " Indiquez pourquoi le paiement déclaré n'a pas été reçu ou ne correspond pas."}
            </p>
            {paymentAction === "dispute" && (
              <div>
                <label className={labelCls}>Motif de contestation *</label>
                <textarea className={inputCls} rows={4} minLength={3} maxLength={300} value={disputeMotif}
                  onChange={(e) => setDisputeMotif(e.target.value)} placeholder="Décrivez le motif de contestation…" />
              </div>
            )}
            <div className="flex gap-2 justify-end">
              <button disabled={busy} onClick={() => setPaymentActionTarget(null)} className="px-4 py-2 bg-slate-100 text-slate-700 text-xs font-bold rounded-xl cursor-pointer">Annuler</button>
              <button disabled={busy || (paymentAction === "dispute" && disputeMotif.trim().length < 3)}
                onClick={() => void submitPaymentAction()}
                className={`px-4 py-2 text-white text-xs font-bold rounded-xl cursor-pointer disabled:opacity-50 ${paymentAction === "confirm" ? "bg-emerald-600" : "bg-rose-600"}`}>
                {busy ? "Traitement…" : paymentAction === "confirm" ? "Confirmer la réception" : "Enregistrer la contestation"}
              </button>
            </div>
          </div>
        </div>
      )}''', "Transporteur payment modal")

print("OK — modifications appliquées aux trois fichiers.")
print("Aucune migration SQL, commande Git ou modification de Supabase n'a été exécutée.")
