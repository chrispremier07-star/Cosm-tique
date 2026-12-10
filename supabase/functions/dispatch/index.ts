// Envoi des notifications vers les canaux externes : notifications du navigateur (Web Push) et WhatsApp.
// Appelée par un Database Webhook à chaque insertion dans `outbox`, et toutes les minutes par une tâche
// planifiée pour reprendre les envois en échec. Ne traite que ce que la cliente a accepté : la file
// `outbox` n'est alimentée qu'en fonction de ses préférences (voir la migration).
import { createClient } from "npm:@supabase/supabase-js@2.47.10";
import webpush from "npm:web-push@3.6.7";

const env = (k: string, required = true) => {
  const v = Deno.env.get(k) ?? "";
  if (required && !v) throw new Error(`Variable d'environnement manquante : ${k}`);
  return v;
};

const SUPABASE_URL = env("SUPABASE_URL");
const SERVICE_KEY = env("SUPABASE_SERVICE_ROLE_KEY");
const DISPATCH_SECRET = env("DISPATCH_SECRET");
const SITE_URL = env("SITE_URL").replace(/\/+$/, "");
const VAPID_PUBLIC = env("VAPID_PUBLIC_KEY", false);
const VAPID_PRIVATE = env("VAPID_PRIVATE_KEY", false);
const VAPID_SUBJECT = env("VAPID_SUBJECT", false) || "mailto:mercycaresauthentique@gmail.com";
const WA_TOKEN = env("WA_TOKEN", false);
const WA_PHONE_ID = env("WA_PHONE_ID", false);
const WA_TEMPLATE_ORDER = env("WA_TEMPLATE_ORDER", false) || "mc_suivi_commande";
const WA_TEMPLATE_MARKETING = env("WA_TEMPLATE_MARKETING", false) || "mc_actualite";
const WA_LANG = env("WA_TEMPLATE_LANG", false) || "fr";
const WA_UNSUB_BUTTON = (env("WA_MARKETING_UNSUB_BUTTON", false) || "true") !== "false";

if (VAPID_PUBLIC && VAPID_PRIVATE) webpush.setVapidDetails(VAPID_SUBJECT, VAPID_PUBLIC, VAPID_PRIVATE);

const db = createClient(SUPABASE_URL, SERVICE_KEY, { auth: { persistSession: false } });

type Job = {
  id: number; channel: "push" | "whatsapp"; user_id: string; attempts: number; category: string;
  title: string; body: string; link: string | null; whatsapp_phone: string | null; unsub_token: string | null;
};

// Comparaison en temps constant du secret partagé.
const sameSecret = (a: string, b: string) => {
  const x = new TextEncoder().encode(a), y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  let d = 0;
  for (let i = 0; i < x.length; i++) d |= x[i] ^ y[i];
  return d === 0;
};

// Texte accepté par les modèles WhatsApp : pas de saut de ligne, pas plus de 4 espaces, 1 024 caractères au plus.
const waText = (s: string, max = 1024) => s.replace(/[\r\n\t]+/g, " ").replace(/ {4,}/g, "   ").trim().slice(0, max) || "-";

async function sendPush(job: Job): Promise<[string, string?]> {
  if (!VAPID_PUBLIC || !VAPID_PRIVATE) return ["skipped", "Clés VAPID non configurées"];
  const { data: subs, error } = await db.from("push_subscriptions").select("id, endpoint, p256dh, auth").eq("user_id", job.user_id);
  if (error) return ["retry", error.message];
  if (!subs?.length) return ["skipped", "Aucun appareil abonné"];
  const payload = JSON.stringify({
    title: job.title,
    body: job.body,
    url: SITE_URL + "/" + (job.link ?? "#compte-notifications"),
    tag: job.category + "-" + job.id,
  });
  let delivered = 0, lastErr = "";
  for (const s of subs) {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 86400, urgency: job.category === "commande" ? "high" : "normal" });
      delivered++;
    } catch (e) {
      const code = (e as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) await db.from("push_subscriptions").delete().eq("id", s.id); // appareil désabonné
      lastErr = `${code ?? ""} ${(e as Error).message}`.trim();
    }
  }
  return delivered ? ["sent"] : ["retry", lastErr];
}

async function sendWhatsApp(job: Job): Promise<[string, string?]> {
  if (!WA_TOKEN || !WA_PHONE_ID) return ["skipped", "WhatsApp Business non configuré"];
  if (!job.whatsapp_phone) return ["skipped", "Numéro WhatsApp absent"];
  const template = job.category === "commande" ? WA_TEMPLATE_ORDER : WA_TEMPLATE_MARKETING;
  const res = await fetch(`https://graph.facebook.com/v21.0/${WA_PHONE_ID}/messages`, {
    method: "POST",
    headers: { Authorization: `Bearer ${WA_TOKEN}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      messaging_product: "whatsapp",
      to: "225" + job.whatsapp_phone,
      type: "template",
      template: {
        name: template,
        language: { code: WA_LANG },
        components: [
          { type: "body", parameters: [{ type: "text", text: waText(job.title, 120) }, { type: "text", text: waText(job.body) }] },
          // Modèle marketing : bouton « Se désabonner » dont l'adresse se termine par le jeton personnel.
          ...(job.category !== "commande" && WA_UNSUB_BUTTON && job.unsub_token
            ? [{ type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: job.unsub_token }] }]
            : []),
        ],
      },
    }),
  });
  if (res.ok) return ["sent"];
  const txt = (await res.text()).slice(0, 400);
  // 4xx : erreur définitive (modèle refusé, numéro invalide…), sauf limitation de débit.
  return res.status >= 500 || res.status === 429 ? ["retry", `${res.status} ${txt}`] : ["failed", `${res.status} ${txt}`];
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("Méthode non autorisée", { status: 405 });
  const given = req.headers.get("x-dispatch-secret") ?? "";
  if (!sameSecret(given, DISPATCH_SECRET)) return new Response("Accès refusé", { status: 401 });

  const { data: jobs, error } = await db.rpc("claim_outbox", { p_limit: 50 });
  if (error) return new Response(JSON.stringify({ error: error.message }), { status: 500 });

  const result = { sent: 0, failed: 0, skipped: 0, retry: 0 };
  for (const job of (jobs ?? []) as Job[]) {
    let outcome: [string, string?];
    try {
      outcome = job.channel === "push" ? await sendPush(job) : await sendWhatsApp(job);
    } catch (e) {
      outcome = ["retry", (e as Error).message];
    }
    await db.rpc("finish_outbox", { p_id: job.id, p_status: outcome[0], p_error: outcome[1] ?? null });
    result[outcome[0] as keyof typeof result]++;
  }
  return new Response(JSON.stringify(result), { headers: { "Content-Type": "application/json" } });
});
