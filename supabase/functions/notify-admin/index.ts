// Supabase Edge Function: notify-admin
// Sends a push notification to the admin's devices when a visitor sends a request.
// Called by the database trigger (notifications.sql) with header x-hook-secret,
// or by the admin page "Send a test" button (with the admin's login token).
//
// Secrets to set (Edge Functions → Secrets):
//   VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT (e.g. mailto:you@gmail.com),
//   HOOK_SECRET (any long random text, same as in notifications.sql),
//   ADMIN_EMAILS (your admin email), SITE_URL (e.g. https://www.funandluck.live/)
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const env = (k: string, d = "") => Deno.env.get(k) ?? d;
const SITE_URL = env("SITE_URL").replace(/\/?$/, "/");
const ADMIN_EMAILS = env("ADMIN_EMAILS").toLowerCase().split(",").map((s) => s.trim()).filter(Boolean);
const HOOK_SECRET = env("HOOK_SECRET");

webpush.setVapidDetails(env("VAPID_SUBJECT", "mailto:admin@example.com"), env("VAPID_PUBLIC_KEY"), env("VAPID_PRIVATE_KEY"));
// server key: legacy service_role, or the new secret key (both are provided by Supabase automatically)
const SERVER_KEY = env("SUPABASE_SERVICE_ROLE_KEY") || (() => { try { return JSON.parse(env("SUPABASE_SECRET_KEYS", "{}")).default ?? ""; } catch { return ""; } })();
const db = createClient(env("SUPABASE_URL"), SERVER_KEY, { auth: { persistSession: false } });

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-hook-secret",
};
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...cors, "Content-Type": "application/json" } });
const money = (v: number, c: string) => (c === "$" || !c ? "$" + v : v + " " + c);

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json().catch(() => ({}));
    let payload: Record<string, string>;

    if (HOOK_SECRET && req.headers.get("x-hook-secret") === HOOK_SECRET) {
      // from the database trigger: a new request
      const r = body.record ?? body;
      if (!r || r.source !== "site" || r.status !== "pending") return json({ skipped: true });
      const { data: w } = await db.from("wheels").select("prize_title, price, currency").eq("id", r.wheel_id).maybeSingle();
      const nums = [...(r.nums ?? [])].sort((a: number, b: number) => a - b);
      const amount = w ? money(Number(w.price) * nums.length, w.currency) : "";
      payload = {
        title: `🎡 New request: ${r.name}`,
        body: `${w?.prize_title ?? "Wheel"} · #${nums.join(", #")}${amount ? " · " + amount : ""}\nCheck your Whish, then approve.`,
        url: SITE_URL + "#/admin",
        tag: String(r.id),
      };
    } else {
      // "Send a test" from the admin page: must be the logged-in admin
      const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      const { data } = await db.auth.getUser(token);
      const u = data?.user;
      if (!u || u.is_anonymous || !ADMIN_EMAILS.includes((u.email ?? "").toLowerCase())) return json({ error: "Not allowed" }, 401);
      payload = { title: "🔔 Notifications are on", body: "You'll get one for every new request.", url: body.url || SITE_URL + "#/admin", tag: "test" };
    }

    const { data: subs, error } = await db.from("push_subs").select("endpoint, sub");
    if (error) return json({ error: error.message }, 500);
    let sent = 0;
    await Promise.all((subs ?? []).map(async (s) => {
      try {
        await webpush.sendNotification(s.sub, JSON.stringify(payload), { TTL: 86400, urgency: "high" });
        sent++;
      } catch (e) {
        const code = (e as { statusCode?: number }).statusCode;
        if (code === 404 || code === 410) await db.from("push_subs").delete().eq("endpoint", s.endpoint); // device unsubscribed
        else console.error("push failed", code, e);
      }
    }));
    return json({ sent, devices: subs?.length ?? 0 });
  } catch (e) {
    return json({ error: String(e) }, 500);
  }
});
