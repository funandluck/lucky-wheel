// GINGO on Supabase: this file takes the place of the old Node server.
// The game's own files (app.js, admin.js) still call "/api/…" and listen to "/events";
// here those calls go to the database functions in gingo.sql, and live updates come from Supabase Realtime.
// It uses the same Supabase project and keys as the Lucky Wheel site (../config.js).
import * as CFG from "../config.js";
const { SUPABASE_URL, SUPABASE_ANON_KEY } = CFG;
window.GINGO_VAPID = CFG.VAPID_PUBLIC_KEY || "";

const APP = document.querySelector("script[data-app]")?.dataset.app;

function banner(msg) {
  const d = document.createElement("div");
  d.textContent = msg;
  d.style.cssText = "position:fixed;left:0;right:0;top:0;z-index:9999;background:#b3261e;color:#fff;font:700 15px Cairo,sans-serif;text-align:center;padding:10px";
  document.body.appendChild(d);
}

let sb = null;
try {
  if (!SUPABASE_URL || !SUPABASE_ANON_KEY) throw new Error("no keys");
  const { createClient } = await import("https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm");
  sb = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, { auth: { persistSession: true, autoRefreshToken: true } });
} catch (e) {
  banner("GINGO مش موصول بالداتابيز (config.js)");
}

// ---------------------------------------------------------------- "/api/…" → database
const realFetch = window.fetch.bind(window);
const reply = (status, obj) => new Response(JSON.stringify(obj), { status, headers: { "Content-Type": "application/json" } });
class ApiError extends Error { constructor(msg, status = 400) { super(msg); this.status = status; } }

function dbError(error) {
  const m = (error && error.message) || "";
  if (/not_admin|JWT|jwt/i.test(m)) return new ApiError("لازم تفوت كأدمن", 401);
  if (/Failed to fetch|NetworkError|network/i.test(m)) return new ApiError("مشكلة بالاتصال، جرّب كمان مرة");
  return new ApiError(m || "خطأ");
}
async function rpc(fn, args) {
  if (!sb) throw new ApiError("مش موصول بالداتابيز");
  const { data, error } = await sb.rpc(fn, args);
  if (error) throw dbError(error);
  return data;
}
async function isAdminSession() {
  const { data } = await sb.auth.getSession();
  const u = data?.session?.user;
  if (!u || u.is_anonymous) return false;
  const { data: ok } = await sb.rpc("is_admin");
  return !!ok;
}

async function route(path, query, body) {
  if (path === "/api/state") return rpc("gingo_state");
  if (path === "/api/order") return rpc("gingo_order", { p_name: body.name, p_phone: body.phone, p_count: body.count, p_agree: !!body.agree });
  if (path === "/api/my") return rpc("gingo_my", { p_tokens: (query.get("tokens") || "").split(",").filter(Boolean).slice(0, 50) });
  if (path === "/api/admin/login") {
    if (!sb) throw new ApiError("مش موصول بالداتابيز");
    const email = String(body.email || "").trim(), password = String(body.password || "");
    if (!email || !password) throw new ApiError("اكتب الإيميل وكلمة السر", 401);
    const { error } = await sb.auth.signInWithPassword({ email, password });
    if (error) throw new ApiError(/invalid/i.test(error.message) ? "الإيميل أو كلمة السر غلط" : error.message, 401);
    if (!(await isAdminSession())) { await sb.auth.signOut(); throw new ApiError("هيدا الحساب مش أدمن", 401); }
    return { token: "supabase" };
  }
  if (path.startsWith("/api/admin/")) {
    if (!sb || !(await isAdminSession())) throw new ApiError("لازم تفوت كأدمن", 401);
    if (path === "/api/admin/push-save")
      return rpc("gingo_push", { p_action: "save", p_body: { sub: body.sub, fnUrl: SUPABASE_URL.replace(/\/+$/, "") + "/functions/v1/notify-gingo",
        siteUrl: new URL("./", location.href).href } });
    if (path === "/api/admin/push-remove") return rpc("gingo_push", { p_action: "remove", p_body: { endpoint: body.endpoint } });
    if (path === "/api/admin/push-test") {
      const { data, error } = await sb.functions.invoke("notify-gingo", { body: { test: true } });
      if (error) throw new ApiError(/not found|404/i.test(error.message || "") ? "الـ function notify-gingo مش موجودة بـ Supabase" : (error.message || "خطأ"));
      return data;
    }
    return rpc("gingo_admin", { p_action: path.slice("/api/admin/".length), p_body: body || {} });
  }
  throw new ApiError("not found", 404);
}

window.fetch = async (input, init = {}) => {
  const url = new URL(typeof input === "string" ? input : input.url, location.href);
  const i = url.pathname.indexOf("/api/");
  if (url.origin !== location.origin || i < 0) return realFetch(input, init);
  let body = {};
  try { body = init.body ? JSON.parse(init.body) : {}; } catch (e) {}
  try { return reply(200, await route(url.pathname.slice(i), url.searchParams, body)); }
  catch (e) { return reply(e.status || 400, { error: e.message || "خطأ" }); }
};

// ---------------------------------------------------------------- "/events" → Supabase Realtime
let latest = null; // last public state seen (for the automatic draw)
const sources = new Set();
function track(kind, payload) {
  if (kind === "state") latest = payload;
  if (kind === "draw" && payload && payload.state) latest = payload.state;
  if (latest) latest._seenAt = Date.now();
}
async function freshState() {
  try { const s = await rpc("gingo_state"); track("state", s); sources.forEach((src) => src._emit("state", s)); } catch (e) {}
}

class LiveEvents {
  constructor() {
    this.listeners = {}; this.onerror = null; this.closed = false;
    sources.add(this);
    if (!sb) { setTimeout(() => this.onerror && this.onerror(new Event("error")), 0); return; }
    this.ch = sb.channel("gingo-" + Math.random().toString(36).slice(2))
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "gingo_events" }, (m) => {
        const r = m.new || {};
        track(r.kind, r.payload);
        this._emit(r.kind, r.payload);
      })
      .subscribe((status) => {
        if (status === "SUBSCRIBED") freshState(); // like the server: the current state right after connecting
        else if ((status === "CHANNEL_ERROR" || status === "TIMED_OUT") && !this.closed) this.onerror && this.onerror(new Event("error"));
      });
  }
  addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); }
  removeEventListener(type, fn) { this.listeners[type] = (this.listeners[type] || []).filter((f) => f !== fn); }
  _emit(type, data) { (this.listeners[type] || []).forEach((fn) => { try { fn({ data: JSON.stringify(data) }); } catch (e) { console.error(e); } }); }
  close() { this.closed = true; sources.delete(this); if (this.ch) sb.removeChannel(this.ch); }
}
const RealEventSource = window.EventSource;
window.EventSource = function (url, opts) {
  const u = new URL(url, location.href);
  if (u.origin === location.origin && u.pathname.endsWith("/events")) return new LiveEvents();
  return new RealEventSource(url, opts);
};

// coming back to the screen: catch up on anything missed
document.addEventListener("visibilitychange", () => { if (!document.hidden && sources.size) freshState(); });

// ---------------------------------------------------------------- automatic draw
// The database draws only when the next draw is due, so many screens asking at once still give one draw.
let ticking = false;
setInterval(async () => {
  const s = latest;
  if (!sb || ticking || !s || s.status !== "running" || !(s.autoSeconds >= 10) || !s.lastDrawAt) return;
  const now = s.serverTime + (Date.now() - s._seenAt);
  if (now < s.lastDrawAt + s.autoSeconds * 1000) return;
  ticking = true;
  await new Promise((r) => setTimeout(r, Math.random() * 600));
  try { await sb.rpc("gingo_tick"); } catch (e) {}
  setTimeout(() => { ticking = false; if (latest === s) freshState(); }, 4000); // the live "draw" message normally arrives first
}, 1000);

// ---------------------------------------------------------------- start the game page
if (APP) {
  const s = document.createElement("script");
  s.src = APP;
  document.body.appendChild(s);
}
