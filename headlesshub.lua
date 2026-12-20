// Headless Hub key server — Cloudflare Worker (optional, stronger than the plain key list)
//
// What it does
//   GET /check?key=ABC&uid=123   -> { ok: true, expires: "2027-01-31" | null }
//                                   or { ok: false, reason: "invalid" | "expired" | "wrong_user" }
//   GET /script?key=ABC&uid=123  -> (optional) returns your hub script ONLY if the key is valid.
//                                   Needs the SCRIPT_URL variable. This is what makes the key system hard to bypass.
//
// Keys live in a KV namespace bound as KEYS. Key name = the key, value = JSON (everything optional):
//   {"expires":"2027-01-31","userId":12345,"note":"for Dave","disabled":false}
//   - expires : last valid day (UTC). Leave out = never expires.
//   - userId  : lock to one Roblox account. Leave out = locks to the FIRST account that uses it
//               (set BIND_ON_FIRST_USE to "false" in Settings -> Variables to turn that off).
//   - disabled: true = revoked right now.
// TIMED KEYS (new): a key can have "duration":"1d"|"3d"|"7d"|"30d"|"life". The clock starts the FIRST time a player uses it
//   (expiresAt = that moment + duration). "life" never expires. Load them in bulk at  YOUR-WORKER-URL/admin  (needs the ADMIN_TOKEN secret).
// GET / is the "Get Key" website (also /dashboard, /shop, /discord and /terms pages, purple/black theme; Discord invite = DISCORD_URL below); POST /api/generate hands out a fresh random key (see issueKey).
// Plain values also work (value "1" = a normal never-expiring key).
// BANS / SUSPENSIONS (new): POST /admin/ban {uid,kind:"ban"|"suspend",minutes,why,nm}, /admin/unban {uid}, /admin/bans (ADMIN_TOKEN); public GET /ban/check?uid=&key=.
//   Stored in one KV entry "sys:bans". /script also refuses banned/suspended accounts. Owner IDs can never be banned (OWNER_IDS).
// OWNER ANNOUNCEMENTS (new): POST /admin/announce (needs the ADMIN_TOKEN) publishes a message; GET /announce is public and
//   is what every hub client polls. Stored in KV under the reserved name "sys:announce" (never usable as a key).
//   ANNOUNCE_MINUTES (optional variable) = how long an announcement stays live. Default 10.

// ---- self-service keys (the "Get Key" website) ------------------------------------------------
// Settings (all optional, add in Worker -> Settings -> Variables):
//   KEY_HOURS        how long a generated key lasts. Default 24. Use 0 for keys that never expire.
//   COOLDOWN_HOURS   one new key per visitor (IP) per this many hours. Default = KEY_HOURS (or 24 if 0).
//   TURNSTILE_SITEKEY + TURNSTILE_SECRET   (optional) Cloudflare captcha; leave unset to skip it.
//   SITE_TITLE       text on the page. Default "Headless Hub".
//   CHECKPOINTS / CHECKPOINT_SECONDS   override the constants of the same name defined below (how many timers, how long each).
const ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // no look-alike characters (0/O, 1/I)
const genKey = () => {
  const b = crypto.getRandomValues(new Uint8Array(12));
  const c = (i) => ALPHABET[b[i] % ALPHABET.length];
  const part = (o) => c(o) + c(o + 1) + c(o + 2) + c(o + 3);
  return "HH-" + part(0) + "-" + part(4) + "-" + part(8);
};
const sha = async (t) =>
  [...new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(t)))].map((x) => x.toString(16).padStart(2, "0")).join("");

// ---- CHECKPOINTS (edit these two numbers to make the Get Key page easier or harder) -------------------
const CHECKPOINTS = 2;            // how many timers a visitor must sit through before the key is shown
const CHECKPOINT_SECONDS = 60;    // how long each timer is, in seconds (enforced by the server, not just the page)
const SESSION_EXPIRE_MIN = 30;    // a started session is thrown away after this many minutes of nothing happening
// (Optional Worker variables CHECKPOINTS / CHECKPOINT_SECONDS override the two numbers above without editing code.)
const cpTotal = (env) => Math.max(1, Math.min(10, Math.floor(Number(env && env.CHECKPOINTS) || CHECKPOINTS)));
const cpSeconds = (env) => Math.max(1, Math.min(600, Math.floor(Number(env && env.CHECKPOINT_SECONDS) || CHECKPOINT_SECONDS)));

const hasKV = (env) => env.KEYS && typeof env.KEYS.get === "function";
const clientIp = (request) => request.headers.get("cf-connecting-ip") || "unknown";

async function captchaOk(env, request, body) {
  if (!env.TURNSTILE_SECRET) return true;
  const fd = new FormData();
  fd.append("secret", env.TURNSTILE_SECRET);
  fd.append("response", (body && body.token) || "");
  fd.append("remoteip", clientIp(request));
  try {
    const v = await (await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", { method: "POST", body: fd })).json();
    return !!v.success;
  } catch (_) { return false; }
}

// The visitor's existing, still-live key (1 key per IP), or null.
async function existingKey(env, ipId) {
  const existing = await env.KEYS.get(ipId);
  if (!existing) return null;
  const raw = await env.KEYS.get(existing);
  if (raw === null) return null;
  let rec = {};
  try { rec = JSON.parse(raw) || {}; } catch (_) {}
  return { key: existing, expiresAt: rec.expiresAt || null };
}

// ONE checkpoint session per IP at a time, stored in KV as  cps:<hash of IP>  =
//   { token, done, startedAt, created }   done = checkpoints finished, startedAt = server time the CURRENT timer began.
// The page never decides anything: the server compares Date.now() against startedAt.
const sessView = (env, s) => {
  const total = cpTotal(env), secs = cpSeconds(env);
  const remaining = s.done >= total ? 0 : Math.max(0, s.startedAt + secs * 1000 - Date.now());
  return { total, seconds: secs, done: s.done, current: Math.min(total, s.done + 1), remainingMs: remaining, complete: s.done >= total };
};
const saveSess = (env, sid, s) => env.KEYS.put(sid, JSON.stringify(s), { expirationTtl: Math.max(60, SESSION_EXPIRE_MIN * 60) });
async function loadSess(env, sid) {
  const raw = await env.KEYS.get(sid);
  if (raw === null) return null;
  let s = null;
  try { s = JSON.parse(raw); } catch (_) {}
  // v:2 = sessions made by this version. Leftovers from older versions (no v) are discarded so they can never carry an elapsed timer.
  if (!s || s.v !== 2 || typeof s.token !== "string" || !Number.isFinite(s.startedAt) || !Number.isFinite(s.done)) return null;
  if (s.startedAt > Date.now() + 5000) return null; // impossible future timestamp
  return s;
}

// POST /api/checkpoint  {action:"start"|"next", token?}
async function checkpoint(env, request, body) {
  if (!hasKV(env)) return J({ ok: false, reason: "no_storage" }, 500);
  const ip = await sha(clientIp(request));
  const sid = "cps:" + ip;
  const action = body && body.action;
  if (action === "start") {
    const ex = await existingKey(env, "ip:" + ip);
    if (ex) return J({ ok: true, hasKey: true, key: ex.key, expiresAt: ex.expiresAt, reused: true });
    let s = await loadSess(env, sid);
    if (s) {
      // Reload / second tab: progress (s.done) is kept, but the CURRENT checkpoint's timer always restarts from now,
      // so a stale or elapsed timer can never be inherited and nobody can skip a wait.
      if (s.done < cpTotal(env)) { s.startedAt = Date.now(); await saveSess(env, sid, s); }
      return J({ ok: true, token: s.token, resumed: true, ...sessView(env, s) });
    }
    if (!(await captchaOk(env, request, body))) return J({ ok: false, reason: "captcha" }, 403);
    const t = crypto.getRandomValues(new Uint8Array(16));
    s = { token: [...t].map((x) => x.toString(16).padStart(2, "0")).join(""), v: 2, done: 0, startedAt: Date.now(), created: Date.now() };
    await saveSess(env, sid, s);
    return J({ ok: true, token: s.token, ...sessView(env, s) });
  }
  if (action === "next") {
    const s = await loadSess(env, sid);
    if (!s || s.token !== (body && body.token)) return J({ ok: false, reason: "no_session" }, 403);
    if (s.done >= cpTotal(env)) return J({ ok: true, ...sessView(env, s) });
    const v = sessView(env, s);
    if (v.remainingMs > 0) return J({ ok: false, reason: "too_early", ...v }, 429);
    s.done += 1;
    s.startedAt = Date.now(); // next timer starts now, server side
    await saveSess(env, sid, s);
    return J({ ok: true, ...sessView(env, s) });
  }
  return J({ ok: false, reason: "bad_action" }, 400);
}

// POST /api/generate {token}  -> the key, only once every checkpoint is finished.
async function issueKey(env, request, body) {
  if (!hasKV(env)) return J({ ok: false, reason: "no_storage" }, 500);
  const hours = env.KEY_HOURS === undefined || env.KEY_HOURS === "" ? 24 : Number(env.KEY_HOURS);
  const cooldownH = env.COOLDOWN_HOURS ? Number(env.COOLDOWN_HOURS) : hours > 0 ? hours : 24;
  const ip = await sha(clientIp(request));
  const ipId = "ip:" + ip, sid = "cps:" + ip;
  // Same visitor within the cooldown gets their existing key back (stops key farming).
  const ex = await existingKey(env, ipId);
  if (ex) return J({ ok: true, key: ex.key, expiresAt: ex.expiresAt, reused: true });
  const s = await loadSess(env, sid);
  if (!s || s.token !== (body && body.token)) return J({ ok: false, reason: "no_session" }, 403);
  if (s.done < cpTotal(env)) return J({ ok: false, reason: "not_finished", ...sessView(env, s) }, 403);
  await env.KEYS.delete(sid); // a session pays for exactly one key
  const key = genKey();
  const rec = { created: Date.now() };
  if (hours > 0) rec.expiresAt = Date.now() + hours * 3600 * 1000;
  const putOpts = hours > 0 ? { expirationTtl: Math.max(60, Math.ceil(hours * 3600) + 3600) } : undefined;
  await env.KEYS.put(key, JSON.stringify(rec), putOpts);
  await env.KEYS.put(ipId, key, { expirationTtl: Math.max(60, Math.ceil(cooldownH * 3600)) });
  return J({ ok: true, key, expiresAt: rec.expiresAt || null });
}

// ---- website: shared shell, Get Key page, Discord page, Terms page -------------------------------
const DISCORD_URL = "https://discord.gg/jFkth8tPh3";
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const siteTitle = (env) => esc((env && env.SITE_TITLE) || "Headless Hub");

const CSS = `
:root{--bg:#050309;--p1:#a855f7;--p2:#7c3aed;--p3:#c084fc;--p4:#4c1d95;--ink:#f3eaff;--mute:#a595c4;--line:rgba(168,85,247,.28);--glass:rgba(22,12,40,.62);--ok:#4ade80;--bad:#ff6b8a;--ease:cubic-bezier(.22,1,.36,1)}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
html{scroll-behavior:smooth;color-scheme:dark}
body{margin:0;min-height:100vh;display:flex;flex-direction:column;font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;color:var(--ink);background:var(--bg);overflow-x:hidden;font-size:17px;line-height:1.55}
a{color:var(--p3);text-decoration:none;transition:color .2s}a:hover{color:#fff}
::selection{background:var(--p2);color:#fff}
.bg{position:fixed;inset:0;z-index:-1;overflow:hidden;background:radial-gradient(1200px 700px at 50% -10%,#1d0b3a 0,transparent 65%),#050309}
.bg i{position:absolute;border-radius:50%;filter:blur(90px);opacity:.55;will-change:transform;animation:drift 22s ease-in-out infinite alternate}
.bg i:nth-child(1){width:560px;height:560px;left:-8%;top:-10%;background:#6d28d9}
.bg i:nth-child(2){width:480px;height:480px;right:-6%;top:25%;background:#a21caf;animation-duration:28s;animation-delay:-8s;opacity:.4}
.bg i:nth-child(3){width:520px;height:520px;left:25%;bottom:-18%;background:#4c1d95;animation-duration:25s;animation-delay:-14s}
.bg:after{content:"";position:absolute;inset:0;background-image:linear-gradient(rgba(168,85,247,.07) 1px,transparent 1px),linear-gradient(90deg,rgba(168,85,247,.07) 1px,transparent 1px);background-size:64px 64px;-webkit-mask-image:radial-gradient(ellipse at 50% 30%,#000 0,transparent 70%);mask-image:radial-gradient(ellipse at 50% 30%,#000 0,transparent 70%)}
.bg b{position:absolute;bottom:-20px;width:var(--s);height:var(--s);left:var(--x);border-radius:50%;background:radial-gradient(circle,#e9d5ff,rgba(168,85,247,0) 70%);opacity:0;animation:float var(--t) linear var(--dl) infinite;will-change:transform,opacity}
@keyframes drift{from{transform:translate3d(0,0,0) scale(1)}to{transform:translate3d(60px,40px,0) scale(1.15)}}
@keyframes float{0%{transform:translate3d(0,0,0);opacity:0}12%{opacity:.9}85%{opacity:.6}100%{transform:translate3d(var(--dx),-108vh,0);opacity:0}}
nav{position:sticky;top:0;z-index:20;display:flex;align-items:center;justify-content:space-between;gap:14px;padding:14px clamp(16px,4vw,44px);background:rgba(8,4,16,.6);backdrop-filter:blur(16px);-webkit-backdrop-filter:blur(16px);border-bottom:1px solid var(--line);animation:down .7s var(--ease) both}
.logo{display:flex;align-items:center;gap:12px;font-weight:800;letter-spacing:.16em;font-size:17px;color:#fff;text-transform:uppercase}
.logo span{display:grid;place-items:center;width:38px;height:38px;border-radius:12px;background:linear-gradient(135deg,var(--p1),var(--p4));box-shadow:0 0 22px rgba(168,85,247,.55);transition:transform .5s var(--ease),box-shadow .3s}
.logo:hover span{transform:rotate(-10deg) scale(1.1);box-shadow:0 0 34px rgba(192,132,252,.85)}
.links{display:flex;gap:6px;flex-wrap:wrap}
.links a{position:relative;padding:9px 16px;border-radius:12px;color:var(--mute);font-weight:600;font-size:15px;transition:color .25s,background .25s,transform .25s var(--ease)}
.links a:hover{color:#fff;background:rgba(168,85,247,.16);transform:translateY(-2px)}
.links a.on{color:#fff;background:rgba(168,85,247,.22)}
main{flex:1;width:min(1080px,94vw);margin:0 auto;padding:clamp(28px,6vw,64px) 0 40px}
.hero{text-align:center;margin-bottom:34px}
.pill{display:inline-flex;align-items:center;gap:8px;padding:7px 16px;border-radius:99px;font-size:13px;letter-spacing:.14em;text-transform:uppercase;font-weight:700;color:var(--p3);background:rgba(168,85,247,.12);border:1px solid var(--line)}
.pill:before{content:"";width:8px;height:8px;border-radius:50%;background:var(--ok);box-shadow:0 0 10px var(--ok);animation:pulse 1.8s ease-in-out infinite}
h1{margin:18px 0 10px;font-size:clamp(36px,7vw,64px);line-height:1.05;letter-spacing:.06em;text-transform:uppercase;font-weight:900;background:linear-gradient(100deg,#fff 0,#e9d5ff 30%,#a855f7 60%,#fff 100%);background-size:220% auto;-webkit-background-clip:text;background-clip:text;color:transparent;animation:shine 6s linear infinite}
h2{margin:0 0 12px;font-size:clamp(24px,4vw,32px)}
.lead{margin:0 auto;max-width:620px;color:var(--mute);font-size:clamp(16px,2.4vw,19px)}
.card{position:relative;border-radius:26px;padding:clamp(24px,4vw,40px);background:var(--glass);border:1px solid var(--line);backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px);box-shadow:0 24px 70px rgba(0,0,0,.55),inset 0 1px 0 rgba(255,255,255,.06);transform:perspective(900px) rotateX(var(--rx,0deg)) rotateY(var(--ry,0deg)) translateY(var(--ty,0px));transition:transform .45s var(--ease),border-color .3s,box-shadow .4s}
.card:before{content:"";position:absolute;inset:-1px;border-radius:inherit;padding:1px;background:radial-gradient(420px circle at var(--mx,50%) var(--my,0%),rgba(192,132,252,.9),transparent 45%);-webkit-mask:linear-gradient(#000 0 0) content-box,linear-gradient(#000 0 0);-webkit-mask-composite:xor;mask-composite:exclude;opacity:0;transition:opacity .35s;pointer-events:none}
.card:hover{--ty:-4px;border-color:rgba(192,132,252,.5);box-shadow:0 30px 80px rgba(0,0,0,.6),0 0 60px rgba(124,58,237,.25),inset 0 1px 0 rgba(255,255,255,.08)}
.card:hover:before{opacity:1}
.main-card{width:min(560px,100%);margin:0 auto;text-align:center}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:20px;margin-top:26px}
.feat{padding:26px;text-align:left}
.feat .ic{display:grid;place-items:center;width:52px;height:52px;border-radius:16px;font-size:26px;margin-bottom:14px;background:linear-gradient(135deg,rgba(168,85,247,.35),rgba(76,29,149,.35));border:1px solid var(--line);transition:transform .5s var(--ease)}
.feat:hover .ic{transform:scale(1.14) rotate(-6deg)}
.feat h3{margin:0 0 6px;font-size:19px}.feat p{margin:0;color:var(--mute);font-size:15px}
.btn{position:relative;overflow:hidden;display:inline-flex;align-items:center;justify-content:center;gap:10px;width:100%;padding:18px 26px;border:0;border-radius:16px;font-family:inherit;font-weight:800;font-size:18px;line-height:1;letter-spacing:.03em;color:#fff;cursor:pointer;background:linear-gradient(135deg,#a855f7,#6d28d9 60%,#a855f7);background-size:200% 100%;box-shadow:0 10px 30px rgba(124,58,237,.45),inset 0 1px 0 rgba(255,255,255,.3);transition:transform .3s var(--ease),box-shadow .3s,background-position .6s var(--ease),opacity .2s}
.btn:hover:not(:disabled){transform:translateY(-3px) scale(1.015);background-position:100% 0;box-shadow:0 16px 44px rgba(168,85,247,.6),inset 0 1px 0 rgba(255,255,255,.35)}
.btn:active:not(:disabled){transform:translateY(0) scale(.98)}
.btn:disabled{opacity:.45;cursor:not-allowed;filter:saturate(.5)}
.btn:focus-visible,a:focus-visible{outline:2px solid var(--p3);outline-offset:3px}
.btn:after{content:"";position:absolute;top:0;left:-70%;width:45%;height:100%;background:linear-gradient(100deg,transparent,rgba(255,255,255,.35),transparent);transform:skewX(-20deg);transition:left .7s var(--ease)}
.btn:hover:not(:disabled):after{left:130%}
.btn.ghost{background:rgba(168,85,247,.14);border:1px solid var(--line);box-shadow:none;color:var(--ink)}
.btn.ghost:hover:not(:disabled){background:rgba(168,85,247,.28);box-shadow:0 10px 30px rgba(124,58,237,.3)}
.btn.discord{background:linear-gradient(135deg,#7c3aed,#5b21b6 60%,#7c3aed);background-size:200% 100%;width:auto;display:inline-flex;padding:18px 38px}
.rip{position:absolute;border-radius:50%;background:rgba(255,255,255,.45);transform:scale(0);animation:rip .65s ease-out forwards;pointer-events:none}
@keyframes rip{to{transform:scale(1);opacity:0}}
.steps{display:flex;gap:10px;margin:0 0 22px}
.steps i{flex:1;height:8px;border-radius:5px;background:rgba(168,85,247,.16);transition:background .4s,box-shadow .4s}
.steps i.done{background:linear-gradient(90deg,#a855f7,#c084fc);box-shadow:0 0 14px rgba(168,85,247,.7)}
.steps i.cur{background:linear-gradient(90deg,#a855f7,#6d28d9);background-size:200% 100%;animation:barflow 1.6s linear infinite}
.cplabel{font-size:14px;letter-spacing:.18em;text-transform:uppercase;color:var(--p3);font-weight:700;margin:0 0 16px}
.ring{position:relative;width:230px;height:230px;margin:0 auto 24px;animation:breathe 4s ease-in-out infinite}
.ring svg{transform:rotate(-90deg);overflow:visible;filter:drop-shadow(0 0 14px rgba(168,85,247,.65))}
.ring circle{fill:none;stroke-width:12}
.ring .bgc{stroke:rgba(168,85,247,.14)}
.ring .fg{stroke:url(#g);stroke-linecap:round;transition:stroke-dashoffset .25s linear}
.ring b{position:absolute;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;font-size:64px;font-weight:900;font-variant-numeric:tabular-nums;text-shadow:0 0 28px rgba(192,132,252,.8)}
.ring b small{font-size:13px;letter-spacing:.2em;color:var(--mute);font-weight:700;text-shadow:none}
.ring.ready .fg{stroke:#c084fc}.ring.ready{animation:readypop .6s var(--ease)}
.key{margin:8px 0 18px;padding:22px 16px;border-radius:16px;background:rgba(0,0,0,.5);border:1px dashed rgba(192,132,252,.55);font:800 clamp(20px,5vw,28px) ui-monospace,Menlo,Consolas,monospace;letter-spacing:.08em;word-break:break-all;color:#fff;text-shadow:0 0 22px rgba(168,85,247,.8);animation:pop .7s var(--ease) both}
pre{text-align:left;margin:18px 0 0;padding:16px;border-radius:14px;background:rgba(0,0,0,.45);border:1px solid var(--line);font-size:13px;color:#d8c8f2;white-space:pre-wrap;word-break:break-all}
.msg{margin-top:16px;font-size:15px;color:var(--mute)}.msg:empty{display:none}.err{color:var(--bad)}
.cf{margin:0 0 18px;display:flex;justify-content:center}.hide{display:none!important}
.discord-box{margin-top:34px;display:flex;flex-wrap:wrap;gap:22px;align-items:center;justify-content:space-between}
.discord-box h2{margin:0 0 6px}.discord-box p{margin:0;color:var(--mute)}
.dicon{flex:none;width:64px;height:64px;border-radius:20px;display:grid;place-items:center;font-size:32px;background:linear-gradient(135deg,#7c3aed,#4c1d95);box-shadow:0 0 30px rgba(124,58,237,.6);animation:bob 3.4s ease-in-out infinite}
.tos h2{margin:30px 0 8px;font-size:21px;color:#fff}.tos h2:first-child{margin-top:0}
.tos p,.tos li{color:#cdbfe6;font-size:16px}.tos ul{padding-left:22px;margin:8px 0}.tos li{margin:5px 0}
.upd{color:var(--mute);font-size:14px;margin-top:6px}
footer{margin-top:auto;padding:30px clamp(16px,4vw,44px) 34px;text-align:center;color:var(--mute);font-size:14px;border-top:1px solid var(--line);background:rgba(6,3,12,.6);backdrop-filter:blur(10px)}
footer .fl{display:flex;gap:22px;justify-content:center;flex-wrap:wrap;margin-bottom:12px}
footer .fl a{color:var(--mute);font-weight:600;position:relative}footer .fl a:hover{color:#fff}
footer .fl a:after{content:"";position:absolute;left:0;bottom:-3px;height:2px;width:100%;background:linear-gradient(90deg,var(--p1),var(--p3));transform:scaleX(0);transform-origin:left;transition:transform .35s var(--ease)}
footer .fl a:hover:after{transform:scaleX(1)}
footer small{display:block;opacity:.75;margin-top:4px}
.rise{animation:rise .85s var(--ease) both;animation-delay:var(--d,0s)}
@keyframes rise{from{opacity:0;transform:translate3d(0,34px,0) scale(.97)}to{opacity:1;transform:none}}
@keyframes down{from{opacity:0;transform:translateY(-100%)}to{opacity:1;transform:none}}
@keyframes shine{to{background-position:-220% 0}}
@keyframes pulse{50%{opacity:.4;transform:scale(.8)}}
@keyframes barflow{to{background-position:-200% 0}}
@keyframes breathe{50%{transform:scale(1.025)}}
@keyframes readypop{40%{transform:scale(1.09)}}
@keyframes pop{from{opacity:0;transform:scale(.8)}to{opacity:1;transform:none}}
@keyframes bob{50%{transform:translateY(-8px) rotate(4deg)}}
@media(max-width:640px){body{font-size:16px}nav{flex-direction:column;padding:12px}.links a{padding:8px 12px;font-size:14px}.ring{width:200px;height:200px}.ring b{font-size:54px}.discord-box{justify-content:center;text-align:center}.btn.discord{width:100%}.dicon{margin:0 auto}}
@media(prefers-reduced-motion:reduce){*,*:before,*:after{animation:none!important;transition:none!important;scroll-behavior:auto!important}.bg b{display:none}.rise{opacity:1}}
.main-card.wide{width:min(820px,100%)}
.field{display:block;text-align:left;margin:0 0 16px}
.field>span{display:block;font-size:13px;letter-spacing:.14em;text-transform:uppercase;font-weight:700;color:var(--p3);margin:0 0 8px}
.in{width:100%;padding:16px 18px;border-radius:14px;border:1px solid var(--line);background:rgba(0,0,0,.45);color:var(--ink);font:inherit;font-size:17px;outline:0;transition:border-color .25s,box-shadow .25s,background .25s}
.in:focus{border-color:var(--p1);box-shadow:0 0 0 4px rgba(168,85,247,.2);background:rgba(0,0,0,.6)}
.in::placeholder{color:#6f6288}.in.mono{font-family:ui-monospace,Menlo,Consolas,monospace;letter-spacing:.08em;text-transform:uppercase}
#res{margin-top:28px;text-align:left;animation:rise .7s var(--ease) both}
.resh{display:flex;flex-wrap:wrap;align-items:center;gap:12px;justify-content:space-between}.typ{color:var(--mute);font-weight:600}
.badge{display:inline-flex;align-items:center;gap:8px;padding:7px 16px;border-radius:99px;font-size:13px;font-weight:800;letter-spacing:.14em;text-transform:uppercase;border:1px solid}
.badge:before{content:"";width:8px;height:8px;border-radius:50%;background:currentColor;box-shadow:0 0 10px currentColor}
.b-active{color:var(--ok);background:rgba(74,222,128,.1);border-color:rgba(74,222,128,.35)}
.b-lifetime{color:#fcd34d;background:rgba(252,211,77,.1);border-color:rgba(252,211,77,.4)}
.b-unused{color:var(--p3);background:rgba(168,85,247,.14);border-color:var(--line)}
.b-expired,.b-revoked{color:var(--bad);background:rgba(255,107,138,.1);border-color:rgba(255,107,138,.35)}
.cd{display:grid;grid-template-columns:repeat(4,1fr);gap:12px;margin:20px 0 14px}
.cd div{padding:18px 6px;border-radius:18px;background:rgba(0,0,0,.45);border:1px solid var(--line);text-align:center;transition:transform .3s var(--ease),border-color .3s}
.cd div:hover{transform:translateY(-4px);border-color:rgba(192,132,252,.6)}
.cd b{display:block;font-size:clamp(30px,7vw,48px);font-weight:900;font-variant-numeric:tabular-nums;line-height:1.1;text-shadow:0 0 24px rgba(168,85,247,.75)}
.cd small{font-size:12px;letter-spacing:.2em;color:var(--mute);font-weight:700}
.bar{height:10px;border-radius:6px;background:rgba(168,85,247,.16);overflow:hidden}
.bar i{display:block;height:100%;width:0;border-radius:6px;background:linear-gradient(90deg,#6d28d9,#c084fc);box-shadow:0 0 14px rgba(168,85,247,.7);transition:width 1s var(--ease)}
.big{margin:22px 0 4px;padding:26px 18px;border-radius:18px;text-align:center;font-size:clamp(20px,4vw,28px);font-weight:800;background:linear-gradient(135deg,rgba(168,85,247,.2),rgba(0,0,0,.4));border:1px solid var(--line);text-shadow:0 0 22px rgba(168,85,247,.7)}
.kv{display:grid;grid-template-columns:repeat(auto-fit,minmax(230px,1fr));gap:14px;margin:20px 0}
.kv div{padding:16px;border-radius:16px;background:rgba(0,0,0,.35);border:1px solid var(--line);min-width:0;animation:rise .6s var(--ease) both}
.kv span{display:block;font-size:12px;letter-spacing:.16em;text-transform:uppercase;color:var(--mute);font-weight:700;margin-bottom:6px}
.kv b{font-size:16px;word-break:break-word}
.acts{display:flex;flex-wrap:wrap;gap:12px}.acts .btn{flex:1 1 200px;width:auto;text-decoration:none}
.sub{margin:30px 0 12px;font-size:22px}
.how{margin:0 0 18px;padding-left:24px;color:#cdbfe6}.how li{margin:8px 0}.how.lg{font-size:18px}.how b{color:#fff}
.chan{display:inline-block;padding:2px 12px;border-radius:10px;background:rgba(168,85,247,.2);border:1px solid var(--line);color:#fff;font-weight:800;white-space:nowrap}
.shop{grid-template-columns:repeat(auto-fit,minmax(280px,1fr))}
.prod{text-align:left}.prod .ic{display:grid;place-items:center;width:56px;height:56px;border-radius:18px;font-size:28px;margin-bottom:14px;background:linear-gradient(135deg,rgba(168,85,247,.35),rgba(76,29,149,.35));border:1px solid var(--line);transition:transform .5s var(--ease)}
.prod:hover .ic{transform:scale(1.14) rotate(-6deg)}.prod h3{margin:0;font-size:24px}
.price small{font-size:18px;font-weight:700;color:var(--mute);-webkit-text-fill-color:var(--mute)}
.price{margin:6px 0 12px;font-size:44px;font-weight:900;background:linear-gradient(100deg,#fff,#c084fc);-webkit-background-clip:text;background-clip:text;color:transparent}
.prod ul{margin:0;padding-left:20px;color:#cdbfe6}.prod li{margin:5px 0}.prod li.ko{color:var(--bad)}
.tagprev{margin-top:16px;padding:14px 18px;border-radius:16px;text-align:center;background:linear-gradient(180deg,#a855f7,#3b0f7a);box-shadow:0 0 30px rgba(168,85,247,.45);animation:bob 3.6s ease-in-out infinite}
.tagprev b{display:block;font-size:20px;letter-spacing:.04em}.tagprev small{opacity:.85}
.buyhow{margin-top:26px;text-align:left}.buyhow .btn.discord{margin-top:8px}
.refund{margin-top:22px;display:flex;gap:22px;align-items:center;flex-wrap:wrap;border-color:rgba(255,107,138,.35)}
.refund>div:last-child{flex:1 1 320px}.refund h2{margin:0 0 6px}.refund p{margin:0;color:#cdbfe6}.refund b{color:#fff}
@media(max-width:640px){.cd{gap:8px}.cd div{padding:12px 2px}.refund{justify-content:center;text-align:center}.how.lg{font-size:16px}}
`;

const CLIENT_FX = `
(function(){
  var rm=matchMedia("(prefers-reduced-motion: reduce)").matches,fine=matchMedia("(hover: hover) and (pointer: fine)").matches;
  document.addEventListener("pointerdown",function(e){
    var b=e.target.closest&&e.target.closest(".btn");if(!b||b.disabled||rm)return;
    var r=b.getBoundingClientRect(),s=Math.max(r.width,r.height)*2,x=document.createElement("span");
    x.className="rip";x.style.cssText="width:"+s+"px;height:"+s+"px;left:"+(e.clientX-r.left-s/2)+"px;top:"+(e.clientY-r.top-s/2)+"px";
    b.appendChild(x);setTimeout(function(){x.remove();},700);
  });
  if(rm||!fine)return;
  document.querySelectorAll(".card").forEach(function(c){
    c.addEventListener("pointermove",function(e){
      var r=c.getBoundingClientRect(),px=(e.clientX-r.left)/r.width,py=(e.clientY-r.top)/r.height,t=c.classList.contains("main-card")?3:5;
      c.style.setProperty("--mx",(px*100)+"%");c.style.setProperty("--my",(py*100)+"%");
      c.style.setProperty("--ry",((px-.5)*t)+"deg");c.style.setProperty("--rx",((.5-py)*t)+"deg");
    });
    c.addEventListener("pointerleave",function(){c.style.setProperty("--rx","0deg");c.style.setProperty("--ry","0deg");});
  });
})();
`;

// deterministic floating particles (CSS-only animation, no JS)
const particles = () => {
  let o = "", s = 7;
  const r = () => ((s = (s * 9301 + 49297) % 233280) / 233280);
  for (let i = 0; i < 22; i++)
    o += `<b style="--x:${Math.round(r() * 100)}%;--s:${Math.round(4 + r() * 9)}px;--t:${Math.round(14 + r() * 16)}s;--dl:-${Math.round(r() * 26)}s;--dx:${Math.round(r() * 120 - 60)}px"></b>`;
  return o;
};

const shell = (env, opts, body, script) => {
  const t = siteTitle(env);
  const nav = (p, label) => `<a href="${p}"${opts.path === p ? ' class="on"' : ""}>${label}</a>`;
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="theme-color" content="#050309"><meta name="description" content="${t} - free keys, dashboard, shop and community.">
<title>${t} - ${opts.title}</title>
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 64 64'%3E%3Crect width='64' height='64' rx='16' fill='%237c3aed'/%3E%3Cpath d='M32 14l16 9v18l-16 9-16-9V23z' fill='none' stroke='white' stroke-width='5'/%3E%3C/svg%3E">
${opts.turnstile && env.TURNSTILE_SITEKEY ? '<script src="https://challenges.cloudflare.com/turnstile/v0/api.js" async defer></script>' : ""}
<style>${CSS}</style></head><body>
<div class="bg" aria-hidden="true"><i></i><i></i><i></i>${particles()}</div>
<nav><a class="logo" href="/"><span>&#9670;</span>${t}</a><div class="links">${nav("/", "Get Key")}${nav("/dashboard", "Dashboard")}${nav("/shop", "Shop")}${nav("/discord", "Discord")}${nav("/terms", "Terms")}</div></nav>
<main>${body}</main>
<footer><div class="fl"><a href="/">Get Key</a><a href="/dashboard">Dashboard</a><a href="/shop">Shop</a><a href="${DISCORD_URL}" target="_blank" rel="noopener">Discord</a><a href="/terms">Terms of Service</a></div>
&copy; ${new Date().getUTCFullYear()} ${t}. All rights reserved.<small>Not affiliated with, endorsed by, or sponsored by Roblox Corporation.</small></footer>
<script>${CLIENT_FX}</script>${script || ""}</body></html>`;
};

const discordCard = (d) => `<div class="card discord-box rise" style="--d:${d}s"><div style="display:flex;gap:20px;align-items:center;flex:1 1 380px"><div class="dicon">&#128172;</div>
<div><h2>Join our Discord</h2><p>Updates, support, giveaways and the community. Ask questions, report bugs, get help.</p></div></div>
<a class="btn discord" href="${DISCORD_URL}" target="_blank" rel="noopener">Join the Discord &rarr;</a></div>`;

const page = (env) => {
  const t = siteTitle(env);
  const body = `<div class="hero"><div class="pill rise">Free &middot; Instant &middot; Secure</div>
<h1 class="rise" style="--d:.08s">${t}</h1><p class="lead rise" id="sub" style="--d:.16s">Finish the checkpoints to unlock your free key.</p></div>
<div class="card main-card rise" style="--d:.24s">
<div id="start">
${env.TURNSTILE_SITEKEY ? '<div class="cf"><div class="cf-turnstile" data-sitekey="' + esc(env.TURNSTILE_SITEKEY) + '"></div></div>' : ""}
<button class="btn" id="go">Start</button></div>
<div id="run" class="hide"><div class="steps" id="steps"></div><div class="cplabel" id="label"></div>
<div class="ring" id="ring"><svg width="230" height="230" viewBox="0 0 230 230"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#c084fc"/><stop offset="1" stop-color="#7c3aed"/></linearGradient></defs>
<circle class="bgc" cx="115" cy="115" r="100"/><circle class="fg" id="fg" cx="115" cy="115" r="100" stroke-dasharray="628.32" stroke-dashoffset="0"/></svg><b><span id="num">0</span><small>SECONDS</small></b></div>
<button class="btn" id="next" disabled>Please wait...</button></div>
<div id="done" class="hide"><div class="key" id="key"></div><button class="btn ghost" id="copy">Copy key</button><a class="btn" id="dash" href="/dashboard" style="margin-top:12px">Open my dashboard</a><pre id="how"></pre></div>
<div class="msg" id="msg"></div></div>
<div class="grid">
<div class="card feat rise" style="--d:.34s"><div class="ic">&#9201;</div><h3>Quick checkpoints</h3><p>A couple of short timers and your key is ready. Checked by the server, so no tricks needed.</p></div>
<div class="card feat rise" style="--d:.42s"><div class="ic">&#128273;</div><h3>One key per person</h3><p>Come back anytime and your active key is waiting for you. No sharing, no reselling.</p></div>
<div class="card feat rise" style="--d:.5s"><div class="ic">&#9889;</div><h3>Works instantly</h3><p>Paste the key into the hub key screen and you are in.</p></div>
<div class="card feat rise" style="--d:.58s"><div class="ic">&#128081;</div><h3>Lifetime key</h3><p>Skip the checkpoints forever. See the <a href="/shop">Shop</a>.</p></div></div>
${discordCard(0.66)}`;
  const script = `<script>
const $=id=>document.getElementById(id),C=628.32;
let token="",total=2,secs=60,cur=1,endAt=0,tick=0,busy=false;
const say=(t,err)=>{$("msg").className="msg"+(err?" err":"");$("msg").textContent=t||"";};
const post=async(url,b)=>{const r=await fetch(url,{method:"POST",headers:{"content-type":"application/json"},body:JSON.stringify(b)});let d;try{d=await r.json();}catch(_){throw new Error("Server error ("+r.status+"). Ask the owner to check the Worker.");}return d;};
const fail=d=>d.reason==="captcha"?"Please complete the captcha first.":d.reason==="no_storage"?"Server not set up: the KV storage named KEYS is not bound to this Worker.":d.reason==="no_session"?"Your session expired. Reload the page to start again.":d.reason==="too_early"?"Not yet, the timer is still running.":"Something went wrong, try again.";
function showKey(d){
  clearInterval(tick);$("start").classList.add("hide");$("run").classList.add("hide");$("done").classList.remove("hide");
  $("key").textContent=d.key;try{localStorage.setItem("hh_key",d.key);}catch(_){}$("dash").href="/dashboard#"+d.key;$("sub").textContent="All checkpoints complete. Here is your key!";
  say(d.expiresAt?"Valid until "+new Date(d.expiresAt).toLocaleString()+(d.reused?" (your existing key)":""):"This key never expires.");
  $("how").textContent='Paste the key into the Headless Hub key screen, or run:\\n\\ngetgenv().Key = "'+d.key+'"\\nloadstring(game:HttpGet("YOUR_SCRIPT_URL"))()';
}
function draw(){
  const left=Math.max(0,endAt-Date.now()),p=Math.min(1,left/(secs*1000));
  $("fg").style.strokeDashoffset=String(C*(1-p));$("num").textContent=Math.ceil(left/1000);
  const ready=left<=0;$("ring").classList.toggle("ready",ready);$("next").disabled=ready?busy:true;
  $("next").textContent=ready?(cur>=total?"Get my key":"Next checkpoint"):"Please wait...";
  if(ready)clearInterval(tick);
}
function run(v){
  total=v.total;secs=v.seconds;cur=v.current;endAt=Date.now()+v.remainingMs;
  $("start").classList.add("hide");$("run").classList.remove("hide");
  $("steps").innerHTML=Array.from({length:total},(_,i)=>'<i class="'+(i<cur-1?"done":i===cur-1?"cur":"")+'"></i>').join("");
  $("label").textContent="Checkpoint "+cur+" of "+total;$("sub").textContent="Stay on this page until the timer ends.";
  clearInterval(tick);draw();if(endAt>Date.now())tick=setInterval(draw,250);
}
$("go").onclick=async()=>{
  $("go").disabled=true;say("Starting...");
  let cf="";const t=document.querySelector('[name="cf-turnstile-response"]');if(t)cf=t.value;
  try{
    const d=await post("/api/checkpoint",{action:"start",token:cf});
    if(!d.ok)throw new Error(fail(d));
    if(d.hasKey)return showKey(d);
    token=d.token;say("");run(d);
  }catch(e){say(e.message,1);$("go").disabled=false;if(window.turnstile)turnstile.reset();}
};
$("next").onclick=async()=>{
  if(busy)return;busy=true;$("next").disabled=true;say("");
  try{
    let d=await post("/api/checkpoint",{action:"next",token});
    if(d.reason==="too_early"){run(d);busy=false;return say("Not yet, wait for the timer.",1);}
    if(!d.ok)throw new Error(fail(d));
    if(d.complete){
      const k=await post("/api/generate",{token});
      if(!k.ok)throw new Error(fail(k));
      return showKey(k);
    }
    run(d);
  }catch(e){say(e.message,1);}
  busy=false;draw();
};
$("copy").onclick=async()=>{try{await navigator.clipboard.writeText($("key").textContent);$("copy").textContent="Copied!";}catch(_){$("copy").textContent="Select and copy manually";}};
</script>`;
  return shell(env, { title: "Get Key", path: "/", turnstile: true }, body, script);
};

const discordPage = (env) => {
  const t = siteTitle(env);
  const body = `<div class="hero"><div class="pill rise">Community</div><h1 class="rise" style="--d:.08s">Join the Discord</h1>
<p class="lead rise" style="--d:.16s">The home of ${t}: news, support, script updates and good company.</p></div>
${discordCard(0.24)}
<div class="grid">
<div class="card feat rise" style="--d:.32s"><div class="ic">&#128226;</div><h3>Announcements</h3><p>Be first to hear about updates, new features and downtime.</p></div>
<div class="card feat rise" style="--d:.4s"><div class="ic">&#128295;</div><h3>Support</h3><p>Key not working? Something broken? Ask in the server and get help.</p></div>
<div class="card feat rise" style="--d:.48s"><div class="ic">&#127881;</div><h3>Community</h3><p>Suggest features, share clips and hang out with other users.</p></div></div>`;
  return shell(env, { title: "Discord", path: "/discord" }, body);
};

const termsPage = (env) => {
  const t = siteTitle(env);
  const body = `<div class="hero"><div class="pill rise">Legal</div><h1 class="rise" style="--d:.08s">Terms of Service</h1>
<p class="lead rise" style="--d:.16s">Please read these before using ${t}.</p></div>
<div class="card tos rise" style="--d:.24s">
<p class="upd">Last updated: ${new Date().toISOString().slice(0, 10)}</p>
<h2>1. Acceptance of terms</h2><p>By visiting this website, requesting a key, or running ${t} (the "Service"), you agree to these Terms of Service. If you do not agree, do not use the Service.</p>
<h2>2. Not affiliated with Roblox</h2><p>${t} is an independent project. It is not affiliated with, endorsed by, sponsored by, or connected to Roblox Corporation. "Roblox" and related names and marks belong to their respective owners.</p>
<h2>3. Use at your own risk</h2><p>Scripts and tools may violate the rules of the games or platforms you use them on and can lead to warnings, bans, or loss of items or accounts. You are solely responsible for how you use the Service and for any consequences. Do not use it on an account you cannot afford to lose.</p>
<h2>4. Acceptable use</h2><ul><li>Do not use the Service to harass, threaten, or harm other people.</li><li>Do not attempt to bypass, crack, tamper with, or abuse the key system, checkpoints, or servers.</li><li>Do not use bots, scripts, VPNs, or proxies to farm keys or avoid limits.</li><li>Do not use the Service for anything illegal.</li><li>Do not copy, leak, redistribute, or sell the script or its source.</li></ul>
<h2>5. Keys</h2><ul><li>One key per person. Keys are personal and tied to your account or device where applicable.</li><li>Do not share, trade, give away, or resell keys. Resellers are banned without refund.</li><li>Keys can expire, and a key's validity period starts as described on the site.</li><li>We may revoke, reset, or deny any key at any time, with or without notice, especially for abuse or suspected abuse.</li><li>Completing checkpoints does not guarantee a key if abuse is detected.</li></ul>
<h2 id="purchases">6. Purchases</h2><ul><li>Paid items (a lifetime key and custom nametags) are bought through our Discord server: join it, open the channel named ${esc(buyChannel(env))} and say what you want. Payment is made in Robux and, together with delivery, is handled there by the owner. This website does not take payments.</li><li>Prices are in Robux, are shown on the <a href="/shop">Shop</a> page and may change. The price you agree to in Discord is the price you pay.</li><li><b>All purchases are final and not refundable.</b> This includes the lifetime key and custom nametags, whether or not you keep using them. By buying you confirm you understand this.</li><li>Items may be removed without compensation if you break these terms, share or resell your key, or are banned for abuse. "Lifetime" means the lifetime of the Service, which may change or end as described below.</li></ul>
<h2>7. No warranty</h2><p>The Service is provided "as is" and "as available" without warranties of any kind, express or implied, including fitness for a particular purpose, reliability, availability, or that it will be free of errors or interruptions. It may change, break, or be discontinued at any time.</p>
<h2>8. Limitation of liability</h2><p>To the fullest extent permitted by law, the owners and contributors of ${t} are not liable for any direct, indirect, incidental, or consequential damages, including bans, lost accounts, lost items, or data loss, arising from your use of the Service.</p>
<h2>9. Privacy</h2><p>To enforce one key per person and prevent abuse, the website processes a hashed form of your network address and stores your session and key records. The Dashboard only ever shows the key you type in and masks your Roblox account. We do not sell your data. Third-party services such as Cloudflare may process requests to deliver the site.</p>
<h2>10. Termination</h2><p>We may suspend or terminate your access at any time for any reason, including breaking these terms.</p>
<h2>11. Changes to these terms</h2><p>We may update these terms at any time. Continued use of the Service after changes means you accept the updated terms. Check this page for the latest version.</p>
<h2>12. Contact</h2><p>Questions, appeals, or reports: join our <a href="${DISCORD_URL}" target="_blank" rel="noopener">Discord server</a> and open a ticket or message the staff.</p>
</div>`;
  return shell(env, { title: "Terms of Service", path: "/terms" }, body);
};

const J = (o, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });

// ---- timed keys: the countdown starts at FIRST USE ----------------------------------------------
// A stored key can carry  "duration": "1d" | "3d" | "7d" | "30d" | "life"  (also "12h", "2d", ... any <number>h or <number>d).
// It has NO expiry until the first valid check. At that moment the Worker stamps
//   redeemedAt = now,  expiresAt = now + duration  (nothing for "life"),  and locks the key to that Roblox account.
const DUR_MS = { h: 3600 * 1000, d: 86400 * 1000 };
function parseDuration(d) {
  d = String(d == null ? "" : d).trim().toLowerCase();
  if (d === "life" || d === "lifetime" || d === "forever" || d === "perm") return "life";
  const m = /^(\d{1,4})\s*(h|d)$/.exec(d);
  if (!m || Number(m[1]) < 1) return null;
  return m[1] + m[2];
}
const durationMs = (d) => (d === "life" ? 0 : Number(d.slice(0, -1)) * DUR_MS[d.slice(-1)]);

async function verify(env, key, uid) {
  key = (key || "").trim();
  uid = (uid || "").trim();
  if (!key || key.length > 128 || !KEY_RE.test(key) || !/^\d{1,20}$/.test(uid)) return { ok: false, reason: "invalid" };
  const raw = await env.KEYS.get(key);
  if (raw === null || key.startsWith("ip:") || key.startsWith("sys:")) return { ok: false, reason: "invalid" };
  let rec = {};
  try { const p = JSON.parse(raw); if (p && typeof p === "object") rec = p; } catch (_) {}
  if (rec.disabled) return { ok: false, reason: "invalid" };
  const now = Date.now();
  if (rec.expiresAt && now > rec.expiresAt) return { ok: false, reason: "expired" };
  if (rec.expires) {
    const end = Date.parse(String(rec.expires).length <= 10 ? rec.expires + "T23:59:59Z" : rec.expires);
    if (!isNaN(end) && now > end) return { ok: false, reason: "expired" };
  }
  let dirty = false;
  if (rec.userId) {
    if (String(rec.userId) !== uid) return { ok: false, reason: "wrong_user" };
  } else if (env.BIND_ON_FIRST_USE !== "false") {
    rec.userId = Number(uid);                       // first use: lock this key to this Roblox account
    dirty = true;
  }
  let started = false;
  const dur = rec.duration ? parseDuration(rec.duration) : null;
  if (dur && !rec.redeemedAt) {                     // first valid use: START THE COUNTDOWN
    rec.redeemedAt = now;
    started = true;
    if (dur !== "life") rec.expiresAt = now + durationMs(dur);
    dirty = true;
  }
  if (dirty) {
    // timed keys vanish from storage a week after they run out (keeps the list tidy); lifetime/plain keys stay forever
    const opts = rec.expiresAt ? { expirationTtl: Math.max(60, Math.ceil((rec.expiresAt - now) / 1000) + 7 * 86400) } : undefined;
    await env.KEYS.put(key, JSON.stringify(rec), opts);
  }
  return {
    ok: true,
    expires: rec.expiresAt ? new Date(rec.expiresAt).toISOString() : rec.expires || null,
    expiresAt: rec.expiresAt || null,
    lifetime: dur === "life",
    duration: dur,
    started,
  };
}

// ---- admin: bulk-load / generate / look up / revoke keys (protected by the ADMIN_TOKEN secret) ----
function tokenOk(env, request) {
  const given = request.headers.get("x-admin-token") || "";
  const want = env.ADMIN_TOKEN || "";
  if (want.length < 12 || given.length !== want.length) return false;   // refuse to run with a weak/missing token
  let diff = 0;
  for (let i = 0; i < want.length; i++) diff |= given.charCodeAt(i) ^ want.charCodeAt(i);
  return diff === 0;
}
const KEY_RE = /^[A-Za-z0-9._\-]{3,64}$/;

async function adminAdd(env, body) {
  const lines = String((body && body.lines) || "").split(/\r?\n/);
  const out = { ok: true, added: 0, skipped: [], bad: [] };
  let n = 0;
  for (const line of lines) {
    const ln = line.trim();
    if (!ln || ln[0] === "#") continue;
    if (++n > 100) return J({ ok: false, reason: "too_many", note: "max 100 lines per request" }, 400);
    const [k, d] = ln.split("|").map((x) => x.trim());
    const dur = parseDuration(d);
    if (!KEY_RE.test(k || "") || k.startsWith("ip:") || !dur) { out.bad.push(ln); continue; }
    if ((await env.KEYS.get(k)) !== null) { out.skipped.push(k); continue; }   // never overwrite an existing key
    await env.KEYS.put(k, JSON.stringify({ duration: dur, created: Date.now() }));
    out.added++;
  }
  return J(out);
}
async function adminGenerate(env, body) {
  const dur = parseDuration(body && body.duration);
  const count = Math.min(50, Math.max(1, parseInt(body && body.count, 10) || 1));
  if (!dur) return J({ ok: false, reason: "bad_duration" }, 400);
  const keys = [];
  while (keys.length < count) {
    const k = genKey();
    if ((await env.KEYS.get(k)) !== null) continue;
    await env.KEYS.put(k, JSON.stringify({ duration: dur, created: Date.now() }));
    keys.push(k);
  }
  return J({ ok: true, duration: dur, keys });
}
async function adminLookup(env, body) {
  const k = String((body && body.key) || "").trim();
  const raw = k ? await env.KEYS.get(k) : null;
  if (raw === null || k.startsWith("ip:") || k.startsWith("sys:")) return J({ ok: false, reason: "not_found" }, 404);
  let rec = {};
  try { rec = JSON.parse(raw) || {}; } catch (_) {}
  const now = Date.now();
  const status = rec.disabled ? "revoked" : rec.expiresAt && now > rec.expiresAt ? "expired"
    : rec.duration && !rec.redeemedAt ? "unused (timer not started)" : "active";
  return J({ ok: true, key: k, status, record: rec,
    remainingHours: rec.expiresAt ? Math.max(0, Math.round((rec.expiresAt - now) / 360000) / 10) : null });
}
async function adminRevoke(env, body) {
  const k = String((body && body.key) || "").trim();
  if (!k || k.startsWith("ip:") || k.startsWith("sys:") || (await env.KEYS.get(k)) === null) return J({ ok: false, reason: "not_found" }, 404);
  await env.KEYS.delete(k);
  return J({ ok: true, deleted: k });
}

// ---- owner announcements (!globalmessage) -----------------------------------------------------
const ANN_KEY = "sys:announce";
const ANN_MAX = 200;            // max characters per announcement
const ANN_GAP_MS = 10000;       // at most one announcement every 10 seconds (rate limit)
const annMinutes = (env) => {
  const n = Number(env.ANNOUNCE_MINUTES);
  return n > 0 && n <= 1440 ? n : 10;
};
// strip control characters, collapse whitespace, cut to ANN_MAX. (The hub also shows it as plain text, never rich text.)
function cleanAnnouncement(t) {
  return String(t == null ? "" : t)
    .replace(/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, ANN_MAX);
}
async function adminAnnounce(env, body) {
  const text = cleanAnnouncement(body && body.text);
  if (!text) return J({ ok: false, reason: "empty" }, 400);
  const now = Date.now();
  let prev = null;
  try { prev = JSON.parse((await env.KEYS.get(ANN_KEY)) || "null"); } catch (_) {}
  if (prev && prev.ts && now - prev.ts < ANN_GAP_MS)
    return J({ ok: false, reason: "rate_limited", retryInSeconds: Math.ceil((ANN_GAP_MS - (now - prev.ts)) / 1000) }, 429);
  const rec = { id: now.toString(36) + Math.floor(Math.random() * 1e6).toString(36), text, ts: now };
  // KV deletes it by itself a bit after it expires (KV's minimum ttl is 60s)
  await env.KEYS.put(ANN_KEY, JSON.stringify(rec), { expirationTtl: Math.max(60, Math.ceil(annMinutes(env) * 60) + 60) });
  annCache = null;              // this isolate shows the new one immediately
  return J({ ok: true, id: rec.id, text, liveForMinutes: annMinutes(env) });
}
// The hub polls this every ~30s from every player, so keep the KV reads cheap: remember the answer for 15s per isolate.
let annCache = null;
async function getAnnouncement(env) {
  const now = Date.now();
  if (!annCache || now - annCache.at > 15000) {
    let rec = null;
    try { rec = JSON.parse((await env.KEYS.get(ANN_KEY)) || "null"); } catch (_) {}
    annCache = { at: now, rec };
  }
  const rec = annCache.rec;
  if (!rec || !rec.ts || !rec.text || now - rec.ts > annMinutes(env) * 60000) return { ok: true, none: true };
  return { ok: true, id: rec.id, text: rec.text, ageSec: Math.max(0, Math.floor((now - rec.ts) / 1000)) };
}

// ---- owner jumpscare prank (!jumpscare <name> <1|2>) --------------------------------------------
// POST /admin/jumpscare {uid, img} (needs the ADMIN_TOKEN) queues one for that Roblox UserId. GET /jumpscare?uid=123 is public:
// every hub client asks "anything for me?" every ~6s and only ever gets items addressed to its own UserId. Items live 60 seconds.
// Kept in KV under the reserved name "sys:js" (a short list). Limits: 1 per target per JS_TARGET_GAP_MS, 1 of any kind per 3s.
const JS_KEY = "sys:js";
const JS_TTL_MS = 60000;
const JS_TARGET_GAP_MS = 30000;
const JS_ANY_GAP_MS = 3000;
const JS_MAX_ITEMS = 20;
async function jsLoad(env) {
  let list = [];
  try { list = JSON.parse((await env.KEYS.get(JS_KEY)) || "[]"); } catch (_) {}
  if (!Array.isArray(list)) list = [];
  const now = Date.now();
  return list.filter((r) => r && r.ts && now - r.ts < JS_TTL_MS);
}
async function adminJumpscare(env, body) {
  const uid = Math.floor(Number(body && body.uid));
  const img = Number(body && body.img) === 2 ? 2 : 1;
  if (!(uid > 0) || uid > 1e13) return J({ ok: false, reason: "bad_uid" }, 400);
  const now = Date.now();
  const list = await jsLoad(env);
  const lastAny = list.reduce((m, r) => Math.max(m, r.ts), 0);
  if (now - lastAny < JS_ANY_GAP_MS) return J({ ok: false, reason: "rate_limited", retryInSeconds: Math.ceil((JS_ANY_GAP_MS - (now - lastAny)) / 1000) }, 429);
  const lastT = list.filter((r) => r.uid === uid).reduce((m, r) => Math.max(m, r.ts), 0);
  if (now - lastT < JS_TARGET_GAP_MS) return J({ ok: false, reason: "rate_limited", retryInSeconds: Math.ceil((JS_TARGET_GAP_MS - (now - lastT)) / 1000) }, 429);
  list.push({ id: now.toString(36) + Math.floor(Math.random() * 1e6).toString(36), uid, img, ts: now });
  await env.KEYS.put(JS_KEY, JSON.stringify(list.slice(-JS_MAX_ITEMS)), { expirationTtl: 120 });
  jsCache = null;
  return J({ ok: true, uid, img });
}
let jsCache = null; // KV reads are cheap-ish, but every hub polls: remember the list for 3s per isolate
async function getJumpscares(env, uid) {
  const now = Date.now();
  if (!jsCache || now - jsCache.at > 3000) jsCache = { at: now, list: await jsLoad(env) };
  const items = jsCache.list.filter((r) => r.uid === uid).map((r) => ({ id: r.id, uid: r.uid, img: r.img, ageSec: Math.max(0, Math.floor((now - r.ts) / 1000)) }));
  return { ok: true, items };
}

// ---- dashboard + shop (no payment code: purchases happen by ticket in the Discord server) ---------
// Shop settings (all optional Worker variables):  LIFETIME_ROBUX (default 900)  NAMETAG_ROBUX (default 400) - prices in Robux
//   BUY_CHANNEL (default "🔑getkey")  LOADER_URL (optional: shown in "how to use")
const priceTxt = (env, name, def) => {
  const p = String((env && env[name]) || def).replace(/[^0-9,]/g, "").slice(0, 9) || def;
  return "R$ " + p;
};
const buyChannel = (env) => String((env && env.BUY_CHANNEL) || "\u{1F511}getkey").slice(0, 40);

// Rate limiter kept in KV: at most `limit` hits per `windowSec` for (name, id). peek=true only checks.
async function rateHit(env, name, id, limit, windowSec, peek) {
  const k = "rl:" + name + ":" + id;
  let r = null;
  try { r = JSON.parse((await env.KEYS.get(k)) || "null"); } catch (_) {}
  const now = Date.now();
  if (!r || typeof r.reset !== "number" || now >= r.reset) r = { n: 0, reset: now + windowSec * 1000 };
  if (r.n >= limit) return { ok: false, retry: Math.max(1, Math.ceil((r.reset - now) / 1000)) };
  if (!peek) {
    r.n++;
    await env.KEYS.put(k, JSON.stringify(r), { expirationTtl: Math.max(60, Math.ceil((r.reset - now) / 1000) + 5) });
  }
  return { ok: true };
}
const maskTxt = (s) => {
  s = String(s || "");
  if (!s) return "";
  if (s.length <= 3) return s[0] + "\u2022\u2022";
  return s.slice(0, 2) + "\u2022\u2022\u2022" + s.slice(-1);
};
const unameCache = new Map();
async function robloxName(id) {
  const c = unameCache.get(id);
  if (c && Date.now() - c.at < 600000) return c.name;
  let name = "";
  try {
    const r = await tfetch("https://users.roblox.com/v1/users/" + encodeURIComponent(id), 2500);
    if (r.ok) name = String((await r.json()).name || "");
  } catch (_) {}
  if (unameCache.size > 200) unameCache.clear();
  unameCache.set(id, { at: Date.now(), name });
  return name;
}

// POST /api/dashboard {key} -> status of THAT key only. Never returns other keys, IPs, or the full Roblox id.
async function dashboardLookup(env, request, body) {
  if (!hasKV(env)) return J({ ok: false, reason: "no_storage" }, 500);
  const ip = await sha(clientIp(request));
  const fl = await rateHit(env, "dfail", ip, 8, 900, true);            // 8 wrong keys per 15 minutes
  if (!fl.ok) return J({ ok: false, reason: "rate_limited", retryInSeconds: fl.retry }, 429);
  const all = await rateHit(env, "dash", ip, 40, 600);                 // 40 lookups per 10 minutes
  if (!all.ok) return J({ ok: false, reason: "rate_limited", retryInSeconds: all.retry }, 429);
  const key = String((body && body.key) || "").trim();
  const miss = async () => { await rateHit(env, "dfail", ip, 8, 900); return J({ ok: false, reason: "not_found" }, 404); };
  if (!KEY_RE.test(key)) return miss();
  const raw = await env.KEYS.get(key);
  if (raw === null) return miss();
  let rec = {};
  try { const p = JSON.parse(raw); if (p && typeof p === "object") rec = p; } catch (_) {}
  const now = Date.now();
  const dur = rec.duration ? parseDuration(rec.duration) : null;
  let exp = rec.expiresAt || null;
  if (!exp && rec.expires) {
    const e = Date.parse(String(rec.expires).length <= 10 ? rec.expires + "T23:59:59Z" : rec.expires);
    if (!isNaN(e)) exp = e;
  }
  const lifetime = dur === "life" || (!dur && !exp);
  const status = rec.disabled ? "revoked" : exp && now > exp ? "expired" : dur === "life" ? "lifetime"
    : dur && !rec.redeemedAt ? "unused" : lifetime ? "lifetime" : "active";
  const label = dur === "life" ? "Lifetime key" : dur ? "Timed key (" + dur + ")" : exp ? (rec.created && exp - rec.created > 0 ? "Free key (" + Math.round((exp - rec.created) / 3600000) + "h)" : "Free key") : "Standard key";
  let total = null;
  if (dur && dur !== "life") total = durationMs(dur);
  else if (exp && rec.created) total = exp - rec.created;
  let lockedTo = null, lockedId = null;
  if (rec.userId) {
    const id = String(rec.userId);
    lockedId = "\u2022\u2022\u2022\u2022" + id.slice(-3);
    const nm = await robloxName(id);
    lockedTo = nm ? maskTxt(nm) : null;
  }
  return J({
    ok: true, serverNow: now, key, status, label, lifetime: status === "lifetime", duration: dur,
    createdAt: rec.created || null, redeemedAt: rec.redeemedAt || null, expiresAt: exp, totalMs: total,
    locked: !!rec.userId, lockedTo, lockedId, used: !!(rec.userId || rec.redeemedAt),
    loader: env.LOADER_URL && /^https:\/\/\S+$/.test(env.LOADER_URL) ? String(env.LOADER_URL).slice(0, 300) : null,
  });
}


const dashboardPage = (env) => {
  const t = siteTitle(env);
  const body = `<div class="hero"><div class="pill rise">Dashboard</div><h1 class="rise" style="--d:.08s">My Key</h1>
<p class="lead rise" style="--d:.16s">Paste your key to see its status, time left and details. Only your own key is shown.</p></div>
<div class="card main-card wide rise" style="--d:.24s">
<form id="f" autocomplete="off"><label class="field"><span>Your key</span><input class="in mono" id="k" placeholder="HH-XXXX-XXXX-XXXX" maxlength="64" spellcheck="false" autocapitalize="characters"></label>
<button class="btn" id="go" type="submit">Look up my key</button></form>
<div class="msg" id="msg"></div>
<div id="res" class="hide">
<div class="resh"><span class="badge" id="badge"></span><span class="typ" id="typ"></span></div>
<div id="cdw"><div class="cd" id="cd"><div><b id="d">0</b><small>DAYS</small></div><div><b id="h">0</b><small>HOURS</small></div><div><b id="m">0</b><small>MINUTES</small></div><div><b id="s">0</b><small>SECONDS</small></div></div>
<div class="bar"><i id="bar"></i></div></div>
<div class="big hide" id="inf"></div>
<div class="kv" id="kv"></div>
<div class="acts"><button class="btn ghost" id="copy" type="button">Copy key</button><a class="btn ghost" href="/shop">Get a lifetime key</a></div>
<h2 class="sub">How to use your key</h2>
<ol class="how"><li>Run ${t} in your executor.</li><li>When the key screen appears, paste your key and press Enter. It is remembered on this device afterwards.</li><li>The countdown starts the first time you use a timed key, and the key locks to the Roblox account that first uses it.</li><li>Lost your key? Open this page again on the device you got it on, or ask in our <a href="${DISCORD_URL}" target="_blank" rel="noopener">Discord</a>.</li></ol>
<pre id="ld" class="hide"></pre></div></div>
<div class="grid"><div class="card feat rise" style="--d:.34s"><div class="ic">&#128273;</div><h3>Need a key?</h3><p>Get a free one in a minute on the <a href="/">Get Key</a> page.</p></div>
<div class="card feat rise" style="--d:.42s"><div class="ic">&#128081;</div><h3>Go lifetime</h3><p>Never worry about expiry again. See the <a href="/shop">Shop</a>.</p></div>
<div class="card feat rise" style="--d:.5s"><div class="ic">&#128274;</div><h3>Private</h3><p>Lookups are rate limited and only ever show the key you typed, never anyone else's.</p></div></div>`;
  const script = `<script>
var $=function(i){return document.getElementById(i)},D=null,skew=0,tk=0;
function say(t,e){$("msg").className="msg"+(e?" err":"");$("msg").textContent=t||"";}
function fmt(ms){return ms?new Date(ms).toLocaleString([],{dateStyle:"medium",timeStyle:"short"}):"-";}
function cell(a,b){var d=document.createElement("div"),s=document.createElement("span"),v=document.createElement("b");s.textContent=a;v.textContent=b;d.appendChild(s);d.appendChild(v);return d;}
function tick(){if(!D)return;var now=Date.now()+skew;
  if(D.status==="lifetime"||!D.expiresAt){return;}
  if(D.status==="unused"||D.status==="revoked"){return;}
  var left=Math.max(0,D.expiresAt-now),x=Math.floor(left/1000);
  $("d").textContent=Math.floor(x/86400);$("h").textContent=Math.floor(x%86400/3600);$("m").textContent=Math.floor(x%3600/60);$("s").textContent=x%60;
  $("bar").style.width=(D.totalMs?Math.min(100,left/D.totalMs*100):100)+"%";
  if(left<=0){clearInterval(tk);D.status="expired";paint();}
}
function paint(){
  var st=D.status,b=$("badge");b.className="badge b-"+st;b.textContent=st;$("typ").textContent=D.label;
  var inf=$("inf"),cd=$("cdw");inf.classList.add("hide");cd.classList.remove("hide");
  if(st==="lifetime"){cd.classList.add("hide");inf.classList.remove("hide");inf.textContent="\\u221E  Lifetime - never expires";}
  else if(st==="unused"){cd.classList.add("hide");inf.classList.remove("hide");inf.textContent="Not started - your "+D.duration+" timer begins the first time you use this key";}
  else if(st==="revoked"){cd.classList.add("hide");inf.classList.remove("hide");inf.textContent="This key was revoked";}
  else if(st==="expired"){["d","h","m","s"].forEach(function(i){$(i).textContent="0"});$("bar").style.width="0%";}
  var kv=$("kv");kv.textContent="";
  kv.appendChild(cell("Key",D.key));kv.appendChild(cell("Type",D.label));
  kv.appendChild(cell("Status",st==="unused"?"Unused (timer not started)":st.charAt(0).toUpperCase()+st.slice(1)));
  if(D.createdAt)kv.appendChild(cell("Created",fmt(D.createdAt)));
  kv.appendChild(cell("Redeemed",D.redeemedAt?fmt(D.redeemedAt):D.used?"In use":"Not used yet"));
  if(st!=="lifetime")kv.appendChild(cell(st==="expired"?"Expired":"Expires",D.expiresAt?fmt(D.expiresAt):st==="unused"?"After "+D.duration+" of use":"-"));
  kv.appendChild(cell("Roblox account",D.locked?(D.lockedTo?D.lockedTo+" ":"")+"(ID "+D.lockedId+")":"Not locked yet - locks to the first account that uses it"));
  var ld=$("ld");if(D.loader){ld.classList.remove("hide");ld.textContent='getgenv().Key = "'+D.key+'"'+String.fromCharCode(10)+'loadstring(game:HttpGet("'+D.loader+'"))()';}else ld.classList.add("hide");
  clearInterval(tk);tick();if(st==="active")tk=setInterval(tick,500);
}
async function look(v){
  v=(v||"").trim();if(!v)return say("Paste your key first.",1);
  $("go").disabled=true;say("Looking...");
  try{
    var r=await fetch("/api/dashboard",{method:"POST",headers:{"content-type":"application/json"},body:JSON.stringify({key:v})});
    var d=await r.json();
    if(!d.ok){$("res").classList.add("hide");
      say(d.reason==="rate_limited"?"Too many tries. Please wait "+Math.ceil((d.retryInSeconds||60)/60)+" min and try again.":d.reason==="not_found"?"Key not found. Check for typos, or it may have expired and been removed.":"Something went wrong, try again.",1);}
    else{D=d;skew=d.serverNow-Date.now();say("");$("res").classList.remove("hide");paint();try{localStorage.setItem("hh_key",d.key);}catch(e){}}
  }catch(e){say("Could not reach the server.",1);}
  $("go").disabled=false;
}
$("f").onsubmit=function(e){e.preventDefault();look($("k").value);};
$("copy").onclick=async function(){try{await navigator.clipboard.writeText(D.key);$("copy").textContent="Copied!";setTimeout(function(){$("copy").textContent="Copy key"},1500);}catch(e){$("copy").textContent="Select and copy manually";}};
(function(){var h=decodeURIComponent((location.hash||"").slice(1)),s="";try{s=localStorage.getItem("hh_key")||"";}catch(e){}
  var v=h||s;if(v){$("k").value=v;look(v);}})();
</script>`;
  return shell(env, { title: "Dashboard", path: "/dashboard" }, body, script);
};

const refundText = () => `<b>All purchases are final and not refundable.</b> Please make sure you want the item before you buy it.`;

const shopPage = (env) => {
  const t = siteTitle(env);
  const ch = esc(buyChannel(env));
  const body = `<div class="hero"><div class="pill rise">Shop</div><h1 class="rise" style="--d:.08s">Shop</h1>
<p class="lead rise" style="--d:.16s">Upgrade your ${t}. Everything is paid for in Robux through our Discord server, it only takes a minute.</p></div>
<div class="grid shop">
<div class="card prod rise" style="--d:.24s"><div class="ic">&#128081;</div><h3>Lifetime Key</h3><div class="price">${esc(priceTxt(env, "LIFETIME_ROBUX", "900"))}<small> Robux</small></div>
<ul><li>Never expires, no more checkpoints</li><li>Locks to your Roblox account</li><li>Works with every update</li></ul></div>
<div class="card prod rise" style="--d:.32s"><div class="ic">&#10024;</div><h3>Custom Nametag</h3><div class="price">${esc(priceTxt(env, "NAMETAG_ROBUX", "400"))}<small> Robux</small></div>
<ul><li>Your own name, subtitle and colors</li><li>Shown to every hub user</li><li class="ko">Final sale, not refundable</li></ul>
<div class="tagprev" aria-hidden="true"><b>YourName</b><small>Your title</small></div></div></div>
<div class="card rise buyhow" style="--d:.4s"><h2>How to buy</h2>
<ol class="how lg"><li><b>Join our Discord</b> with the button below.</li>
<li>Open the channel named <span class="chan">${ch}</span> and open a purchase there.</li>
<li>Say what you want: <b>Lifetime Key</b> or <b>Custom Nametag</b>. For a nametag also send your Roblox username, the text you want and your two colors (names or hex like #A855F7).</li>
<li>You pay in <b>Robux</b>. The owner tells you how and delivers your item right in Discord.</li>
<li>Check your key any time on the <a href="/dashboard">Dashboard</a>.</li></ol>
<a class="btn discord" href="${DISCORD_URL}" target="_blank" rel="noopener">Join the Discord &rarr;</a></div>
<div class="card refund rise" style="--d:.48s"><div class="dicon">&#128737;</div><div><h2>No refunds</h2><p>${refundText(env)} See the <a href="/terms#purchases">Terms of Service</a>.</p></div></div>`;
  return shell(env, { title: "Shop", path: "/shop" }, body);
};

const adminPage = () => `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex">
<title>Key admin</title><style>
*{box-sizing:border-box}body{margin:0;padding:24px 14px;font-family:system-ui,sans-serif;background:#0b0b12;color:#eee;display:flex;justify-content:center}
.w{width:min(680px,100%)}.c{background:rgba(255,255,255,.06);border:1px solid rgba(255,255,255,.12);border-radius:16px;padding:20px;margin-bottom:16px}
h1{margin:0 0 14px;letter-spacing:.1em;font-size:22px}h2{margin:0 0 10px;font-size:16px}
input,textarea,select{width:100%;padding:10px;border-radius:8px;border:1px solid #444;background:#15151f;color:#eee;font:14px ui-monospace,Consolas,monospace;margin:4px 0 10px}
textarea{min-height:150px}button{padding:11px 18px;border:0;border-radius:10px;font-weight:700;color:#fff;cursor:pointer;background:linear-gradient(135deg,#7c5cff,#2fb8ff);margin-right:8px}
button.s{background:#333}.out{white-space:pre-wrap;word-break:break-all;font:13px ui-monospace,Consolas,monospace;color:#c8e6c8;margin-top:10px}.er{color:#ff8a8a}
label{font-size:13px;color:#a9a9bd}.row{display:flex;gap:10px}.row>*{flex:1}
</style></head><body><div class="w"><h1>KEY ADMIN</h1>
<div class="c"><label>Admin token (the ADMIN_TOKEN secret you set in Cloudflare)</label><input id="tok" type="password" autocomplete="off" placeholder="paste your admin token"></div>
<div class="c"><h2>1. Upload a list of keys</h2><label>One per line:  KEY | 1d   (durations: 1d, 3d, 7d, 30d, life)</label>
<textarea id="lines" placeholder="HH-AAAA-BBBB-CCCC | 1d"></textarea><button id="add">Upload keys</button><div class="out" id="o1"></div></div>
<div class="c"><h2>2. Or generate new keys</h2><div class="row"><div><label>Length</label><select id="dur"><option value="1d">1 day</option><option value="3d">3 days</option><option value="7d">7 days</option><option value="30d">30 days</option><option value="life">Lifetime</option></select></div>
<div><label>How many (max 50)</label><input id="cnt" type="number" value="10" min="1" max="50"></div></div><button id="gen">Generate</button><div class="out" id="o2"></div></div>
<div class="c"><h2>3. Check or delete a key</h2><input id="k" placeholder="HH-XXXX-XXXX-XXXX"><button id="look" class="s">Look up</button><button id="del" class="s">Delete key</button><div class="out" id="o3"></div></div>
</div><script>
var $=function(i){return document.getElementById(i)};
function call(path,body,out){out.className="out";out.textContent="Working...";
  return fetch(path,{method:"POST",headers:{"content-type":"application/json","x-admin-token":$("tok").value.trim()},body:JSON.stringify(body)})
  .then(function(r){return r.json().then(function(d){return{s:r.status,d:d}})})
  .then(function(x){if(x.s===401){out.className="out er";out.textContent="Wrong admin token.";return null}return x.d})
  .catch(function(e){out.className="out er";out.textContent="Error: "+e.message;return null});}
$("add").onclick=async function(){
  var all=$("lines").value.split(/\\r?\\n/).filter(function(l){var t=l.trim();return t&&t[0]!=="#"});var a=0,sk=[],bad=[],o=$("o1");
  for(var i=0;i<all.length;i+=25){var d=await call("/admin/add",{lines:all.slice(i,i+25).join("\\n")},o);if(!d)return;if(!d.ok){o.className="out er";o.textContent=JSON.stringify(d);return}
    a+=d.added;sk=sk.concat(d.skipped);bad=bad.concat(d.bad);o.textContent="Uploaded "+Math.min(i+25,all.length)+" of "+all.length+"...";}
  o.textContent="Done. Added "+a+" keys."+(sk.length?"\\nAlready existed (left alone): "+sk.length:"")+(bad.length?"\\nCould not read these lines:\\n"+bad.join("\\n"):"");};
$("gen").onclick=async function(){var d=await call("/admin/generate",{duration:$("dur").value,count:$("cnt").value},$("o2"));
  if(d)$("o2").textContent=d.ok?d.keys.map(function(k){return k+" | "+d.duration}).join("\\n"):JSON.stringify(d);};
$("look").onclick=async function(){var d=await call("/admin/lookup",{key:$("k").value},$("o3"));if(d)$("o3").textContent=d.ok?"Status: "+d.status+(d.remainingHours!=null?"\\nHours left: "+d.remainingHours:"")+"\\n"+JSON.stringify(d.record):"Key not found.";};
$("del").onclick=async function(){if(!confirm("Delete this key for good?"))return;var d=await call("/admin/revoke",{key:$("k").value},$("o3"));if(d)$("o3").textContent=d.ok?"Deleted.":"Key not found.";};
</script></body></html>`;

// ---------------------------------------------------------------- YOUTUBE AUDIO (Music tab)
// /yt/info?id=VIDEOID  -> asks several public Invidious + Piped instances AT THE SAME TIME, health-checks the audio they return,
//                         and answers with a list of working audio URLs (best first) + what each source said.
// /yt/get?u=URL        -> streams that audio through this Worker (not buffered) if the player can't reach the instance itself.
// Workers can't run yt-dlp, so this only works while some public instance is up. Nothing is stored.
const YT_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const YT_SEED_INV = ["inv.nadeko.net", "yewtu.be", "invidious.nerdvpn.de", "invidious.privacyredirect.com", "iv.melmac.space", "invidious.f5.si", "invidious.materialio.us", "inv.tux.pizza"];
const YT_SEED_PIPED = ["pipedapi.kavin.rocks", "api.piped.private.coffee", "pipedapi.adminforge.de", "pipedapi.leptons.xyz", "pipedapi.drgns.space", "pipedapi.reallyaweso.me"];
const YT_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36";
const YT_MAX_BYTES = 40 * 1024 * 1024;

async function tfetch(url, ms, init) {
  const c = new AbortController();
  const t = setTimeout(() => c.abort(), ms);
  try {
    return await fetch(url, { ...(init || {}), signal: c.signal, headers: { "user-agent": YT_UA, accept: "*/*", ...((init && init.headers) || {}) } });
  } finally { clearTimeout(t); }
}
function shuffle(a) { a = a.slice(); for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; } return a; }
function hostOf(u) { try { return new URL(u).hostname; } catch (_) { return ""; } }

async function ytInstances() {
  // live directories (cached 6h by Cloudflare), with the built-in seeds as a fallback; each list is shuffled so one dead host can't block everyone
  let inv = [], piped = [];
  try {
    const r = await tfetch("https://api.invidious.io/instances.json?sort_by=health", 4000, { cf: { cacheTtl: 21600, cacheEverything: true } });
    const d = await r.json();
    for (const [host, info] of d) if (info && info.type === "https" && info.api === true) inv.push(host);
  } catch (_) {}
  try {
    const r = await tfetch("https://piped-instances.kavin.rocks/", 4000, { cf: { cacheTtl: 21600, cacheEverything: true } });
    const d = await r.json();
    for (const i of d) if (i && i.api_url) piped.push(hostOf(i.api_url));
  } catch (_) {}
  inv = [...new Set([...shuffle(inv).slice(0, 8), ...YT_SEED_INV])];
  piped = [...new Set([...shuffle(piped).slice(0, 5), ...YT_SEED_PIPED])];
  return { inv, piped };
}

const itagRank = (it) => (it === 140 ? 0 : it === 251 ? 1 : it === 250 ? 2 : it === 249 ? 3 : 9);
// one candidate list per instance: [{url, ext, mime, itag}]
async function ytFromInvidious(host, id) {
  const r = await tfetch(`https://${host}/api/v1/videos/${id}?local=true&fields=title,lengthSeconds,adaptiveFormats,error`, 6000);
  if (!r.ok) throw new Error("http " + r.status);
  const d = await r.json();
  if (d.error) throw new Error(String(d.error).slice(0, 60));
  const fmts = (d.adaptiveFormats || []).filter((f) => /^audio\//.test(f.type || "") && f.url);
  if (!fmts.length) throw new Error("no audio streams");
  fmts.sort((a, b) => itagRank(Number(a.itag)) - itagRank(Number(b.itag)) || Number(a.bitrate) - Number(b.bitrate));
  const out = fmts.slice(0, 3).map((f) => {
    const mime = String(f.type).split(";")[0];
    return { url: f.url.startsWith("/") ? `https://${host}${f.url}` : f.url, mime, ext: mime.includes("webm") ? "webm" : mime.includes("ogg") ? "ogg" : "m4a", itag: Number(f.itag) };
  });
  return { title: d.title, seconds: Number(d.lengthSeconds) || 0, cands: out };
}
async function ytFromPiped(host, id) {
  const r = await tfetch(`https://${host}/streams/${id}`, 6000);
  if (!r.ok) throw new Error("http " + r.status);
  const d = await r.json();
  if (d.error) throw new Error(String(d.message || d.error).slice(0, 60));
  const fmts = (d.audioStreams || []).filter((f) => f.url && !f.videoOnly);
  if (!fmts.length) throw new Error("no audio streams");
  fmts.sort((a, b) => itagRank(Number(a.itag)) - itagRank(Number(b.itag)) || Number(a.bitrate) - Number(b.bitrate));
  const out = fmts.slice(0, 3).map((f) => {
    const mime = String(f.mimeType || "audio/mp4").split(";")[0];
    return { url: f.url, mime, ext: mime.includes("webm") ? "webm" : mime.includes("ogg") ? "ogg" : "m4a", itag: Number(f.itag) };
  });
  return { title: d.title, seconds: Number(d.duration) || 0, cands: out };
}
// health check: the first kilobyte must really arrive as audio/binary (not an HTML error page)
async function ytProbe(c) {
  const r = await tfetch(c.url, 6000, { headers: { range: "bytes=0-2047" } });
  const ct = (r.headers.get("content-type") || "").toLowerCase();
  const ok = (r.status === 200 || r.status === 206) && (/^(audio|video|application\/octet-stream|binary)/.test(ct));
  const len = Number((r.headers.get("content-range") || "").split("/")[1] || r.headers.get("content-length") || 0);
  try { await r.body.cancel(); } catch (_) {}
  if (!ok) throw new Error("stream " + r.status + " " + ct.slice(0, 30));
  if (len && len > YT_MAX_BYTES) throw new Error("too big");
  return len;
}

async function ytInfo(request, id) {
  if (!YT_ID_RE.test(id || "")) return J({ ok: false, reason: "bad_id" }, 400);
  const { inv, piped } = await ytInstances();
  const jobs = [];
  for (let i = 0; i < Math.max(inv.length, piped.length); i++) { // interleave so both kinds are tried early
    if (inv[i]) jobs.push({ kind: "invidious", host: inv[i], run: () => ytFromInvidious(inv[i], id) });
    if (piped[i]) jobs.push({ kind: "piped", host: piped[i], run: () => ytFromPiped(piped[i], id) });
  }
  const log = [];
  let winner = null, next = 0;
  // 6 workers pull from the queue; the first source whose audio passes the probe wins and the rest stop. (Stays well inside the subrequest limit.)
  const worker = async () => {
    while (!winner && next < jobs.length && next < 14) {
      const j = jobs[next++];
      try {
        const res = await j.run();
        let good = null, size = 0;
        for (const c of res.cands) { try { size = await ytProbe(c); good = c; break; } catch (e) { log.push(`${j.host}: ${e.message}`); } }
        if (good && !winner) winner = { host: j.host, kind: j.kind, title: res.title, seconds: res.seconds, cand: good, others: res.cands.filter((c) => c !== good), size };
        else if (!good) log.push(`${j.host}: no playable stream`);
      } catch (e) { log.push(`${j.host}: ${e && e.name === "AbortError" ? "timeout" : e.message}`); }
    }
  };
  await Promise.all([1, 2, 3, 4, 5, 6].map(worker));
  if (!winner) return J({ ok: false, reason: "no_source", tried: Math.min(next, jobs.length), log: log.slice(0, 12) });
  const self = new URL(request.url).origin;
  const mk = (c) => ({ ext: c.ext, mime: c.mime, direct: c.url, viaWorker: `${self}/yt/get?u=${encodeURIComponent(c.url)}` });
  return J({ ok: true, title: winner.title, seconds: winner.seconds, source: `${winner.kind}:${winner.host}`, formats: [mk(winner.cand), ...winner.others.map(mk)] });
}

async function ytGet(request, u) {
  let t;
  try { t = new URL(u); } catch (_) { return J({ ok: false, reason: "bad_url" }, 400); }
  if (t.protocol !== "https:") return J({ ok: false, reason: "bad_url" }, 400);
  const { inv, piped } = await ytInstances();
  const allowed = new Set([...inv, ...piped]);
  // Piped hands out audio from separate proxy hosts (pipedproxy-*.*), so allow a host that shares the instance's registrable domain
  const reg = (h) => h.split(".").slice(-2).join(".");
  const regs = new Set([...allowed].map(reg));
  if (!(allowed.has(t.hostname) || regs.has(reg(t.hostname)))) return J({ ok: false, reason: "host_not_allowed" }, 403);
  const range = request.headers.get("range");
  const r = await tfetch(t.toString(), 25000, range ? { headers: { range } } : undefined);
  const len = Number(r.headers.get("content-length") || 0);
  if (!r.ok && r.status !== 206) return J({ ok: false, reason: "upstream_" + r.status }, 502);
  if (len > YT_MAX_BYTES) return J({ ok: false, reason: "too_big" }, 413);
  const h = new Headers({ "cache-control": "no-store" });
  for (const k of ["content-type", "content-length", "content-range", "accept-ranges"]) if (r.headers.get(k)) h.set(k, r.headers.get(k));
  return new Response(r.body, { status: r.status, headers: h }); // streamed straight through, never buffered
}

// ---- bans & suspensions (!ban / !suspend / !unban) -----------------------------------------------
// Stored in ONE KV entry, "sys:bans" (a map keyed by Roblox UserId), so every hub's poll costs at most one cached read.
// POST /admin/ban {uid, kind:"ban"|"suspend", minutes, why, nm, by}   (ADMIN_TOKEN) ban = permanent unless minutes>0, suspend needs minutes
// POST /admin/unban {uid}        POST /admin/bans {}  (lists active ones)
// GET  /ban/check?uid=123[&key=KEY]  is public: every hub asks at load and every ~10s. Answers clear | ban | suspend.
// Also enforced server-side: /script refuses banned/suspended accounts, so a client that never runs the check still gets nothing.
// The key a banned account uses is remembered as a short hash (record.kh); that key can't be used to get a clean answer afterwards.
const BANS_KEY = "sys:bans";
const OWNER_IDS = [9755612419, 7379437318];   // can never be banned or suspended
const BAN_MAX_RECORDS = 500;
const BAN_MAX_MINUTES = 60 * 24 * 365;        // longest suspension: 1 year
let bansCache = null;                          // per-isolate, 4s
async function bansLoad(env, fresh) {
  const now = Date.now();
  if (!fresh && bansCache && now - bansCache.at < 4000) return bansCache.map;
  let map = {};
  try { const m = JSON.parse((await env.KEYS.get(BANS_KEY)) || "{}"); if (m && typeof m === "object" && !Array.isArray(m)) map = m; } catch (_) {}
  for (const k of Object.keys(map)) { const r = map[k]; if (!r || (r.until && r.until <= now)) delete map[k]; }  // expired suspensions disappear
  bansCache = { at: now, map };
  return map;
}
async function bansSave(env, map) {
  await env.KEYS.put(BANS_KEY, JSON.stringify(map));
  bansCache = { at: Date.now(), map };
}
async function shortHash(s) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(String(s)));
  return Array.from(new Uint8Array(d)).slice(0, 8).map((b) => b.toString(16).padStart(2, "0")).join("");
}
const cleanTxt = (t, n) => String(t == null ? "" : t).replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").trim().slice(0, n);
function banView(rec, now) {
  if (!rec) return { ok: true, status: "clear", nowMs: now };
  return { ok: true, status: rec.kind === "suspend" ? "suspend" : "ban", why: rec.why || "", by: rec.by || "Owner", untilMs: rec.until || 0, atMs: rec.at || 0, nowMs: now };
}
async function getBanStatus(env, uid, key) {
  const now = Date.now();
  const map = await bansLoad(env, false);
  let rec = map[String(uid)];
  let kh = null;
  if (key && KEY_RE.test(String(key))) {
    kh = await shortHash(String(key).trim());
    if (!rec) rec = Object.values(map).find((r) => Array.isArray(r.kh) && r.kh.includes(kh) && r.kind === "ban");  // a banned person's key can't be reused by another account
    else if (!(rec.kh || []).includes(kh) && (rec.kh || []).length < 5) {
      const fresh = await bansLoad(env, true);
      const r2 = fresh[String(uid)];
      if (r2) { r2.kh = (r2.kh || []).concat([kh]); await bansSave(env, fresh); rec = r2; }
    }
  }
  return banView(rec, now);
}
async function adminBan(env, body) {
  const uid = Math.floor(Number(body && body.uid));
  if (!(uid > 0) || uid > 1e13) return J({ ok: false, reason: "bad_uid" }, 400);
  if (OWNER_IDS.includes(uid)) return J({ ok: false, reason: "protected", note: "the owner and co-owner can't be banned or suspended" }, 400);
  const rl = await rateHit(env, "banadmin", "all", 30, 60);
  if (!rl.ok) return J({ ok: false, reason: "rate_limited", retryInSeconds: rl.retry }, 429);
  const kind = body && body.kind === "suspend" ? "suspend" : "ban";
  let minutes = Math.floor(Number(body && body.minutes) || 0);
  if (kind === "suspend" && !(minutes >= 1)) return J({ ok: false, reason: "bad_duration", note: "a suspension needs a length of at least 1 minute" }, 400);
  minutes = Math.min(Math.max(minutes, 0), BAN_MAX_MINUTES);
  const now = Date.now();
  const map = await bansLoad(env, true);
  if (!map[String(uid)] && Object.keys(map).length >= BAN_MAX_RECORDS) return J({ ok: false, reason: "too_many", note: "unban someone first" }, 400);
  const old = map[String(uid)];
  map[String(uid)] = { uid, kind, why: cleanTxt(body && body.why, 140), nm: cleanTxt(body && body.nm, 40), by: cleanTxt(body && body.by, 30) || "Owner", at: now, until: minutes > 0 ? now + minutes * 60000 : 0, kh: old && old.kh ? old.kh : [] };
  await bansSave(env, map);
  return J({ ok: true, record: map[String(uid)] });
}
async function adminUnban(env, body) {
  const uid = Math.floor(Number(body && body.uid));
  if (!(uid > 0)) return J({ ok: false, reason: "bad_uid" }, 400);
  const map = await bansLoad(env, true);
  const had = !!map[String(uid)];
  if (had) { delete map[String(uid)]; await bansSave(env, map); }
  return J({ ok: true, removed: had });
}
async function adminBans(env) {
  const map = await bansLoad(env, true);
  const list = Object.values(map).sort((a, b) => (b.at || 0) - (a.at || 0)).map((r) => ({ uid: r.uid, kind: r.kind, why: r.why, nm: r.nm, by: r.by, at: r.at, until: r.until, keys: (r.kh || []).length }));
  return J({ ok: true, now: Date.now(), bans: list });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const key = url.searchParams.get("key");
    const uid = url.searchParams.get("uid");
    const HTML = { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" };
    if (url.pathname === "/" || url.pathname === "/getkey") return new Response(page(env), { headers: HTML });
    if (url.pathname === "/discord") return new Response(discordPage(env), { headers: HTML });
    if (url.pathname === "/terms" || url.pathname === "/tos") return new Response(termsPage(env), { headers: HTML });
    if (url.pathname === "/dashboard") return new Response(dashboardPage(env), { headers: HTML });
    if (url.pathname === "/shop") return new Response(shopPage(env), { headers: HTML });
    if (url.pathname === "/api/dashboard") {
      if (request.method !== "POST") return J({ ok: false, reason: "method" }, 405);
      let body = {};
      try { body = await request.json(); } catch (_) {}
      return dashboardLookup(env, request, body);
    }
    if (url.pathname === "/api/checkpoint") {
      if (request.method !== "POST") return J({ ok: false, reason: "method" }, 405);
      let body = {};
      try { body = await request.json(); } catch (_) {}
      return checkpoint(env, request, body);
    }
    if (url.pathname === "/api/generate") {
      if (request.method !== "POST") return J({ ok: false, reason: "method" }, 405);
      let body = {};
      try { body = await request.json(); } catch (_) {}
      return issueKey(env, request, body);
    }
    if (url.pathname === "/admin")
      return new Response(adminPage(), { headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" } });
    if (url.pathname.startsWith("/admin/")) {
      if (request.method !== "POST") return J({ ok: false, reason: "method" }, 405);
      if (!tokenOk(env, request)) return J({ ok: false, reason: "unauthorized" }, 401);
      let body = {};
      try { body = await request.json(); } catch (_) {}
      const act = url.pathname.slice(7);
      if (act === "add") return adminAdd(env, body);
      if (act === "generate") return adminGenerate(env, body);
      if (act === "lookup") return adminLookup(env, body);
      if (act === "revoke") return adminRevoke(env, body);
      if (act === "announce") return adminAnnounce(env, body);
      if (act === "jumpscare") return adminJumpscare(env, body);
      if (act === "ban") return adminBan(env, body);
      if (act === "unban") return adminUnban(env, body);
      if (act === "bans") return adminBans(env);
      return J({ ok: false, reason: "not_found" }, 404);
    }
    if (url.pathname === "/jumpscare") {
      if (!env.KEYS || typeof env.KEYS.get !== "function") return J({ ok: false, reason: "no_storage" }, 500);
      const uid = Math.floor(Number(url.searchParams.get("uid")));
      if (!(uid > 0)) return J({ ok: true, items: [] });
      return J(await getJumpscares(env, uid));
    }
    if (url.pathname === "/ban/check") {
      if (!env.KEYS || typeof env.KEYS.get !== "function") return J({ ok: false, reason: "no_storage" }, 500);
      const u = Math.floor(Number(url.searchParams.get("uid")));
      if (!(u > 0) || u > 1e13) return J({ ok: false, reason: "bad_uid" }, 400);
      return J(await getBanStatus(env, u, url.searchParams.get("key")));
    }
    if (url.pathname === "/announce") {
      if (!env.KEYS || typeof env.KEYS.get !== "function") return J({ ok: false, reason: "no_storage" }, 500);
      return J(await getAnnouncement(env));
    }
    if (url.pathname === "/yt/info") return ytInfo(request, url.searchParams.get("id"));
    if (url.pathname === "/yt/get") return ytGet(request, url.searchParams.get("u"));
    if (url.pathname === "/check") return J(await verify(env, key, uid));
    if (url.pathname === "/script") {
      if (!env.SCRIPT_URL) return J({ ok: false, reason: "not_configured" }, 500);
      const r = await verify(env, key, uid);
      if (!r.ok) return J(r, 403);
      const bs = await getBanStatus(env, Math.floor(Number(uid)), key);
      if (bs.status !== "clear") return J({ ok: false, reason: bs.status === "ban" ? "banned" : "suspended", why: bs.why, untilMs: bs.untilMs }, 403);
      const src = await fetch(env.SCRIPT_URL, { cf: { cacheTtl: 60 } });
      return new Response(await src.text(), { headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" } });
    }
    return J({ ok: false, reason: "not_found" }, 404);
  },
};
