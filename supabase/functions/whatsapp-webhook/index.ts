// Webhook WhatsApp Business (Meta) : une cliente qui répond STOP est désinscrite des messages WhatsApp.
// La signature X-Hub-Signature-256 de Meta est vérifiée avant tout traitement.
import { createClient } from "npm:@supabase/supabase-js@2.47.10";

const env = (k: string) => {
  const v = Deno.env.get(k) ?? "";
  if (!v) throw new Error(`Variable d'environnement manquante : ${k}`);
  return v;
};
const SUPABASE_URL = env("SUPABASE_URL");
const SERVICE_KEY = env("SUPABASE_SERVICE_ROLE_KEY");
const WA_VERIFY_TOKEN = env("WA_VERIFY_TOKEN");
const WA_APP_SECRET = env("WA_APP_SECRET");
const WA_TOKEN = Deno.env.get("WA_TOKEN") ?? "";
const WA_PHONE_ID = Deno.env.get("WA_PHONE_ID") ?? "";

const db = createClient(SUPABASE_URL, SERVICE_KEY, { auth: { persistSession: false } });

const STOP_WORDS = new Set(["STOP", "ARRET", "ARRETER", "DESABONNER", "DESABONNEMENT", "DESINSCRIRE", "UNSUBSCRIBE"]);
const normalizeWord = (s: string) =>
  s.normalize("NFD").replace(/[̀-ͯ]/g, "").toUpperCase().replace(/[^A-Z]/g, "");

// Numéro international reçu de Meta (2250748591994) → format local enregistré (0748591994).
const localPhone = (wa: string) => {
  const d = wa.replace(/\D/g, "");
  return d.startsWith("225") && d.length === 13 ? d.slice(3) : null;
};

async function validSignature(raw: string, header: string | null) {
  if (!header?.startsWith("sha256=")) return false;
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(WA_APP_SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(raw)));
  const hex = Array.from(mac, (b) => b.toString(16).padStart(2, "0")).join("");
  const given = header.slice(7);
  if (given.length !== hex.length) return false;
  let d = 0;
  for (let i = 0; i < hex.length; i++) d |= hex.charCodeAt(i) ^ given.charCodeAt(i);
  return d === 0;
}

async function confirm(to: string) {
  if (!WA_TOKEN || !WA_PHONE_ID) return;
  await fetch(`https://graph.facebook.com/v21.0/${WA_PHONE_ID}/messages`, {
    method: "POST",
    headers: { Authorization: `Bearer ${WA_TOKEN}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      messaging_product: "whatsapp", to, type: "text",
      text: { body: "C'est noté : vous ne recevrez plus de messages Mercy Cares sur WhatsApp. Vous pouvez les réactiver à tout moment dans votre espace client, rubrique Préférences." },
    }),
  }).catch(() => {});
}

Deno.serve(async (req) => {
  const url = new URL(req.url);
  // Vérification de l'URL du webhook par Meta.
  if (req.method === "GET") {
    if (url.searchParams.get("hub.mode") === "subscribe" && url.searchParams.get("hub.verify_token") === WA_VERIFY_TOKEN) {
      return new Response(url.searchParams.get("hub.challenge") ?? "", { status: 200 });
    }
    return new Response("Accès refusé", { status: 403 });
  }
  if (req.method !== "POST") return new Response("Méthode non autorisée", { status: 405 });

  const raw = await req.text();
  if (!(await validSignature(raw, req.headers.get("x-hub-signature-256")))) return new Response("Signature invalide", { status: 401 });

  let payload: any;
  try { payload = JSON.parse(raw); } catch { return new Response("JSON invalide", { status: 400 }); }

  for (const entry of payload?.entry ?? []) {
    for (const change of entry?.changes ?? []) {
      for (const msg of change?.value?.messages ?? []) {
        const text = msg?.type === "text" ? msg.text?.body : msg?.type === "button" ? msg.button?.text : msg?.interactive?.button_reply?.title;
        if (typeof text !== "string" || !STOP_WORDS.has(normalizeWord(text))) continue;
        const phone = localPhone(String(msg.from ?? ""));
        if (!phone) continue;
        const { data } = await db.rpc("whatsapp_optout", { p_phone: phone });
        if ((data ?? 0) > 0) await confirm(String(msg.from));
      }
    }
  }
  // Meta attend toujours une réponse 200 rapide.
  return new Response("ok", { status: 200 });
});
