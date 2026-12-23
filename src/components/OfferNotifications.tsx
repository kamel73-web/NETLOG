import { useEffect, useState } from "react";
import { supabase } from "../lib/supabase";

type Notice = { id: number; message: string };

/** Avertit transporteurs et chauffeurs qu'une offre a été modifiée ou annulée. */
export default function OfferNotifications({ userId, lang }: { userId: string; lang: string }) {
  const [notices, setNotices] = useState<Notice[]>([]);

  useEffect(() => {
    let active = true;
    const load = async () => {
      const { data, error } = await supabase
        .from("offer_notifications")
        .select("id, message")
        .is("read_at", null)
        .order("created_at", { ascending: false })
        .limit(10);
      if (error) console.error("offer_notifications:", error.message);
      else if (active) setNotices(data as Notice[]);
    };
    void load();
    // Rafraîchit au retour sur l'application, sans interrogation permanente (économie de données)
    window.addEventListener("focus", load);
    return () => {
      active = false;
      window.removeEventListener("focus", load);
    };
  }, [userId]);

  if (!notices.length) return null;

  const dismiss = async () => {
    const { error } = await supabase.rpc("mark_offer_notifications_read", { p_ids: notices.map((n) => n.id) });
    if (!error) setNotices([]);
  };

  return (
    <div role="status" className="mb-4 p-4 rounded-2xl border border-amber-200 bg-amber-50 text-xs text-amber-900 space-y-2">
      {notices.map((n) => (
        <p key={n.id} className="font-bold">⚠️ {n.message}</p>
      ))}
      <button type="button" onClick={dismiss} className="font-black underline cursor-pointer">
        {lang === "ar" ? "فهمت" : "J'ai compris"}
      </button>
    </div>
  );
}
