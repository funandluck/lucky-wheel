// Supabase Edge Function: notify-gingo
// GINGO: sends a push notification to the admin's phones when a player orders cards.
// Called by the database (gingo-notify.sql) with header x-hook-secret,
// or by the GINGO admin page "Send a test" button (with the admin's login).
// Uses the SAME secrets as notify-admin (Lucky Wheel): VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const env = (k: string, d = "") => Deno.env.get(k) ?? d;
webpush.setVapidDetails(env("VAPID_SUBJECT", "mailto:admin@example.com"), env("VAPID_PUBLIC_KEY"), env("VAPID_PRIVATE_KEY"));
const SERVER_KEY = env("SUPABASE_SERVICE_ROLE_KEY") || (() => { try { return JSON.parse(env("SUPABASE_SECRET_KEYS", "{}")).default ?? ""; } catch { return ""; } })();
const ANON_KEY = env("SUPABASE_ANON_KEY") || (() => { try { return JSON.parse(env("SUPABASE_PUBLISHABLE_KEYS", "{}")).default ?? ""; } catch { return ""; } })();
const db = createClient(env("SUPABASE_URL"), SERVER_KEY, { auth: { persistSession: false } });

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-hook-secret",
};
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json().catch(() => ({}));
    const { data: st } = await db.from("gingo_settings").select("hook_secret, site_url").eq("id", 1).maybeSingle();
    const adminUrl = (st?.site_url || "") + "admin.html";
    let payload: Record<string, string>;

    if (st?.hook_secret && req.headers.get("x-hook-secret") === st.hook_secret) {
      // from the database: a new order
      const { data: o } = await db.from("gingo_orders").select("id, name, cards, status").eq("id", body.orderId).maybeSingle();
      if (!o || o.status !== "pending") return json({ skipped: true });
      const n = Array.isArray(o.cards) ? o.cards.length : 1;
      payload = {
        title: `🎄 GINGO: طلب جديد من ${o.name}`,
        body: `${n} ${n > 1 ? "أوراق" : "ورقة"} · ${n}$\nشوف الـ Whish وأكّد.`,
        url: adminUrl, tag: "gingo-" + o.id,
      };
    } else {
      // "Send a test" from the GINGO admin page: must be the logged-in admin
      const auth = req.headers.get("authorization") ?? "";
      const asUser = createClient(env("SUPABASE_URL"), ANON_KEY, { global: { headers: { Authorization: auth } }, auth: { persistSession: false } });
      const { data: ok } = await asUser.rpc("is_admin");
      if (!ok) return json({ error: "Not allowed" }, 401);
      payload = { title: "🔔 إشعارات GINGO شغّالة", body: "رح يجيك إشعار مع كل طلب ورقة.", url: adminUrl, tag: "gingo-test" };
    }

    const { data: subs, error } = await db.from("gingo_push_subs").select("endpoint, sub");
    if (error) return json({ error: error.message }, 500);
    let sent = 0;
    await Promise.all((subs ?? []).map(async (s) => {
      try {
        await webpush.sendNotification(s.sub, JSON.stringify(payload), { TTL: 86400, urgency: "high" });
        sent++;
      } catch (e) {
        const code = (e as { statusCode?: number }).statusCode;
        if (code === 404 || code === 410) await db.from("gingo_push_subs").delete().eq("endpoint", s.endpoint);
        else console.error("push failed", code, e);
      }
    }));
    return json({ sent, devices: subs?.length ?? 0 });
  } catch (e) {
    return json({ error: String(e) }, 500);
  }
});
