// Kerma PC Setup - status of every PC, stored in Netlify Blobs (store "kerma-status").
// People sign in with Google (session cookie, any @kermagames.com account: ../shared/auth.mjs).
// "(people)" below = that session or the x-pin header (machines: setup script, terminal).
//   GET    /api/config                       -> { googleClientId, domain } for the sign-in button
//   POST   /api/login         { credential } -> Google ID token -> session cookie
//   POST   /api/logout                       -> clears it
//   GET    /api/me            (session)      -> { email, name }
//   POST   /api/register      (x-pin)        -> { key }  write key for a PC (the setup script asks for the PIN once)
//   POST   /api/status        (x-kerma-key)  -> a PC reports its status (Kerma-Status.ps1, every 5 min)
//   GET    /api/status        (people)       -> { now, pcs: [...] }
//   DELETE /api/status?id=... (people)       -> forget a PC (renamed / retired)
//   POST   /api/log?id=KEY    (x-kerma-key)  -> a PC uploads the log of a setup run (text, last 10 kept per PC)
//   GET    /api/log?id=KEY    (people)       -> { logs: [{ at, size }] } newest first
//   GET    /api/log?id=KEY&at=ISO (people)    -> that log as text
//   POST   /api/command?id=KEY (people)      -> queue an action for that PC, body { action } (only ACTIONS)
//   DELETE /api/command?id=KEY (people)      -> cancel it
//   GET    /api/remote-key (people or x-kerma-key) -> { remoteKey } common Kerma Remote key of the tables
//          (env KERMA_REMOTE_KEY): the setup takes it from here, the panel shows it to set up Companion
//   POST   /api/alerts-test (people)         -> test message to the alert channels (Telegram / Slack)
//   GET    /api/inventory (x-inventory-key)  -> { now, pcs: [...] } only the equipment data of each PC (hardware,
//          Windows, disk, network), read by Kerma Tech Inventory to keep its PCs up to date. Its own read-only
//          key (env INVENTORY_KEY): it cannot change anything here, unlike the PIN.
// The PCs cannot be reached from here (casino LAN): a queued action goes back in the answer
// to the next POST /api/status of that PC (every 5 min) and is deleted then.
// Environment: STATUS_PIN (machines), STATUS_WRITE_KEY (PCs), INVENTORY_KEY (Tech Inventory), and the Google ones of auth.mjs. Never in the repo: it is public.
// 5 wrong PINs in 15 min lock the PIN for 15 min (blob lock/fails), same as Kerma Tips.
import { getStore } from '@netlify/blobs';
import { storeName, isProduction } from '../shared/environment.mjs';
import { notify } from '../shared/notify.mjs';
import { AuthError, readSession, verifyGoogleToken, makeCookie, clearCookie, googleClientId, domain } from '../shared/auth.mjs';

export const config = { path: ['/api/status', '/api/register', '/api/log', '/api/command', '/api/remote-key', '/api/alerts-test', '/api/inventory',
  '/api/config', '/api/login', '/api/logout', '/api/me', '/api/backup', '/api/backup-feed'] };

// ---- copias de configuracion de los PCs (OBS, Stream Deck, HDMI Mirror, tareas de arranque)
//   POST /api/backup?id=KEY        (x-kerma-key) -> zip del PC (Kerma-Status.ps1, solo si cambio, como mucho 1/h)
//   GET  /api/backup?id=KEY        (people)      -> { backups: [{ day, at, size, sha, files }] } mas reciente primero
//   GET  /api/backup?id=KEY&day=D  (people)      -> el zip
//   GET  /api/backup-feed          (x-backup-key)-> { backups: [{ id, day, at, size, sha }] } de todos los PCs
//   GET  /api/backup-feed?id=&day= (x-backup-key)-> el zip (lo baja el Apps Script que las copia al Drive de Kerma)
// Una copia por PC y dia (hora de Monterrey; la ultima del dia gana), BACKUP_DAYS dias. Blobs bk/<ID>/<dia>
// e indice bk-index. BACKUP_KEY (env) solo lee copias: no vale para nada mas.
const BACKUP_DAYS = 30;
const BACKUP_MAX = 4.5 * 1024 * 1024;   // Netlify rechaza ya un cuerpo de 4,8 MB (medido 3-dic)
const mtyDay = (d) => new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Monterrey', year: 'numeric', month: '2-digit', day: '2-digit' }).format(d);
const cleanDay = (v) => (/^\d{4}-\d{2}-\d{2}$/.test(String(v || '')) ? String(v) : '');

async function saveBackup(store, id, bytes, sha) {
  const now = new Date();
  const day = mtyDay(now);
  const entry = { day, at: now.toISOString(), size: bytes.byteLength, sha: String(sha || '').replace(/[^0-9a-f]/gi, '').slice(0, 64) };
  await store.set(`bk/${id}/${day}`, bytes);
  for (let attempt = 0; attempt < 5; attempt++) {
    const prev = await store.getWithMetadata('bk-index', { type: 'json' });
    const index = (prev && prev.data) || {};
    const list = (index[id] || []).filter((b) => b.day !== day);
    list.push(entry);
    list.sort((a, b) => (a.day < b.day ? 1 : -1));
    const drop = list.splice(BACKUP_DAYS);
    index[id] = list;
    const cond = prev ? { onlyIfMatch: prev.etag } : { onlyIfNew: true };
    if ((await store.setJSON('bk-index', index, cond)).modified) {
      for (const d of drop) await store.delete(`bk/${id}/${d.day}`);
      return entry;
    }
  }
  throw new Error('backup-index-conflict');
}

async function sendBackup(store, id, day) {
  const bytes = await store.get(`bk/${id}/${day}`, { type: 'arrayBuffer' });
  if (!bytes) return json({ error: 'not found' }, 404);
  return new Response(bytes, { headers: { 'content-type': 'application/zip', 'cache-control': 'no-store',
    'content-disposition': `attachment; filename="${id}_${day}.zip"` } });
}

const ACTIONS = ['timesync', 'watch_pause', 'watch_resume', 'scarlett_reset'];

const json = (data, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { 'content-type': 'application/json', 'cache-control': 'no-store' } });
const wait = (ms) => new Promise((r) => setTimeout(r, ms));

function removeRetiredTemperature(report) {
  if (report.hardware) delete report.hardware.acpi_max_temperature_c;
  return report;
}

// What Tech Inventory gets of a PC: who it is and its equipment, nothing about apps, users or commands.
const inventoryView = (s) => ({
  id: s.id, key: s.key || null, label: s.label || null, type: s.type || null, game: s.game || null, hostname: s.hostname || null,
  script_version: s.script_version || null, collected_at: s.collected_at || null, received_at: s.received_at || null,
  windows: s.windows || null, hardware: s.hardware || null, disk: s.disk || null,
  network: (Array.isArray(s.network) ? s.network : []).map((n) => ({
    name: n.name || null, desc: n.desc || null, status: n.status || null, mac: n.mac || null, ip: n.ip || null, dhcp: n.dhcp ?? null,
  })),
});

async function checkPin(req, store) {
  const pin = process.env.STATUS_PIN;
  if (!pin) return json({ error: 'not-configured', msg: 'STATUS_PIN is missing in Netlify' }, 503);
  const fails = (await store.get('lock/fails', { type: 'json' })) || { n: 0, since: 0 };
  const live = Date.now() - fails.since < 15 * 60 * 1000 ? fails.n : 0;
  if (live >= 5) return json({ error: 'locked', msg: 'Too many wrong PINs: locked for 15 minutes' }, 429);
  if (req.headers.get('x-pin') !== pin) {
    await store.setJSON('lock/fails', { n: live + 1, since: live ? fails.since : Date.now() });
    await wait(1500);
    return json({ error: 'pin' }, 401);
  }
  if (fails.n) await store.delete('lock/fails');
  return null;
}

// A person signed in with Google, or a machine with the PIN. With the cookie, changes need the
// x-kerma-web header (another site cannot send it without a CORS preflight that we never allow).
async function checkAccess(req, store) {
  if (req.headers.get('x-pin')) return checkPin(req, store);
  const user = readSession(req);
  if (!user) return json({ error: 'login', msg: 'Sign in with your Kerma Google account' }, 401);
  if (req.method !== 'GET' && req.headers.get('x-kerma-web') !== '1') return json({ error: 'csrf' }, 403);
  return null;
}

const cleanId = (v) => (typeof v === 'string' ? v.trim().toUpperCase().replace(/[^A-Z0-9_-]/g, '').slice(0, 40) : '');

const CPU_SAMPLE_INTERVAL_MS = 5 * 60 * 1000;
const CPU_HISTORY_MS = 24 * 60 * 60 * 1000;
const validCpuTemperature = (value) => Number.isFinite(value) && value >= -40 && value <= 150;

function cpuSamples(report, now) {
  const samples = Array.isArray(report?.cpu_temperature_samples) ? report.cpu_temperature_samples : [];
  const value = report?.hardware?.cpu_package_temperature_c;
  const at = Date.parse(report?.received_at);
  const candidates = validCpuTemperature(value) ? [...samples, [at, value]] : samples;
  const buckets = new Map();
  for (const sample of candidates) {
    if (!Array.isArray(sample)) continue;
    const [time, celsius] = sample;
    if (!Number.isFinite(time) || time <= now - CPU_HISTORY_MS || time > now || !validCpuTemperature(celsius)) continue;
    const key = Math.floor(time / CPU_SAMPLE_INTERVAL_MS);
    if (!buckets.has(key) || buckets.get(key)[0] <= time) buckets.set(key, [time, celsius]);
  }
  return [...buckets.values()].sort(([a], [b]) => a - b);
}

function cpuTemperatureSummary(samples) {
  if (!samples.length) return null;
  let max = samples[0];
  let sum = 0;
  for (const sample of samples) {
    if (sample[1] >= max[1]) max = sample;
    sum += sample[1];
  }
  const [latestAt, latestC] = samples[samples.length - 1];
  return {
    latest_c: latestC, latest_at: new Date(latestAt).toISOString(),
    max_c: max[1], max_at: new Date(max[0]).toISOString(),
    average_c: sum / samples.length, sample_count: samples.length,
  };
}

async function savePcReport(store, report) {
  const key = 'pc/' + report.id;
  for (let attempt = 0; attempt < 4; attempt++) {
    const previous = await store.getWithMetadata(key, { type: 'json' });
    const now = Math.max(Date.parse(report.received_at), Date.parse(previous?.data?.received_at) || 0);
    const latest = removeRetiredTemperature(now === Date.parse(report.received_at) ? report : previous.data);
    const latestWithSamples = { ...latest, cpu_temperature_samples: [
      ...cpuSamples(previous?.data, now),
      ...cpuSamples(report, now),
    ] };
    const history = cpuSamples(latestWithSamples, now);
    if (history.length) latestWithSamples.cpu_temperature_samples = history;
    else delete latestWithSamples.cpu_temperature_samples;
    const condition = previous ? { onlyIfMatch: previous.etag } : { onlyIfNew: true };
    if ((await store.setJSON(key, latestWithSamples, condition)).modified) return true;
  }
  return false;
}

export default async (req) => {
  const store = getStore({ name: storeName(), consistency: 'strong' });
  const url = new URL(req.url);
  const path = url.pathname.replace(/\/+$/, '');
  try {
    if (path === '/api/config' && req.method === 'GET') return json({ googleClientId: googleClientId(), domain: domain() });
    if (path === '/api/me' && req.method === 'GET') {
      const user = readSession(req);
      return user ? json(user) : json({ error: 'login' }, 401);
    }
    if (path === '/api/login' && req.method === 'POST') {
      const body = await req.json().catch(() => ({}));
      try {
        const user = await verifyGoogleToken(body.credential);
        return new Response(JSON.stringify(user), { headers: { 'content-type': 'application/json', 'cache-control': 'no-store', 'set-cookie': makeCookie(user) } });
      } catch (e) {
        if (e instanceof AuthError) return json({ error: 'login', msg: e.message }, e.status);
        throw e;
      }
    }
    if (path === '/api/logout' && req.method === 'POST') {
      return new Response('{"ok":true}', { headers: { 'content-type': 'application/json', 'set-cookie': clearCookie() } });
    }
    if (path === '/api/register' && req.method === 'POST') {
      const bad = await checkPin(req, store); if (bad) return bad;
      const key = process.env.STATUS_WRITE_KEY;
      if (!key) return json({ error: 'not-configured', msg: 'STATUS_WRITE_KEY is missing in Netlify' }, 503);
      return json({ key });
    }

    if (path === '/api/status') {
      if (req.method === 'POST') {
        const key = process.env.STATUS_WRITE_KEY;
        if (!key || req.headers.get('x-kerma-key') !== key) { await wait(500); return json({ error: 'key' }, 401); }
        const text = await req.text();
        if (text.length > 200000) return json({ error: 'too big' }, 413);
        const s = removeRetiredTemperature(JSON.parse(text));
        const id = cleanId(s.key) || cleanId(s.hostname);
        if (!id) return json({ error: 'missing key / hostname' }, 400);
        s.id = id;
        s.received_at = new Date().toISOString();
        delete s.cpu_temperature_samples;
        delete s.cpu_temperature_24h;
        if (!(await savePcReport(store, s))) return json({ error: 'report-write-conflict' }, 503);
        const cmd = await store.get('cmd/' + id, { type: 'json' });
        if (cmd) await store.delete('cmd/' + id);
        return json({ ok: true, id, commands: cmd ? [cmd] : [] });
      }
      if (req.method === 'GET') {
        const bad = await checkAccess(req, store); if (bad) return bad;
        const { blobs } = await store.list({ prefix: 'pc/' });
        const pcs = (await Promise.all(blobs.map((b) => store.get(b.key, { type: 'json' })))).filter(Boolean);
        const { blobs: cmds } = await store.list({ prefix: 'cmd/' });
        const pending = {};
        for (const b of cmds) pending[b.key.slice(4)] = await store.get(b.key, { type: 'json' });
        const now = Date.now();
        for (const p of pcs) {
          removeRetiredTemperature(p);
          if (pending[p.id]) p.pending = pending[p.id];
          p.cpu_temperature_24h = cpuTemperatureSummary(cpuSamples(p, now));
          delete p.cpu_temperature_samples;
        }
        return json({ now: new Date(now).toISOString(), pcs });
      }
      if (req.method === 'DELETE') {
        const bad = await checkAccess(req, store); if (bad) return bad;
        const id = cleanId(url.searchParams.get('id'));
        if (!id) return json({ error: 'id' }, 400);
        await store.delete('pc/' + id);
        return json({ ok: true });
      }
    }
    if (path === '/api/inventory' && req.method === 'GET') {
      const key = process.env.INVENTORY_KEY;
      if (!key) return json({ error: 'not-configured', msg: 'INVENTORY_KEY is missing in Netlify' }, 503);
      if (req.headers.get('x-inventory-key') !== key) { await wait(500); return json({ error: 'key' }, 401); }
      const { blobs } = await store.list({ prefix: 'pc/' });
      const pcs = (await Promise.all(blobs.map((b) => store.get(b.key, { type: 'json' })))).filter(Boolean);
      return json({ now: new Date().toISOString(), pcs: pcs.map(removeRetiredTemperature).map(inventoryView) });
    }
    if (path === '/api/log') {
      const id = cleanId(url.searchParams.get('id'));
      if (!id) return json({ error: 'id' }, 400);
      const prefix = 'log/' + id + '/';
      if (req.method === 'POST') {
        const key = process.env.STATUS_WRITE_KEY;
        if (!key || req.headers.get('x-kerma-key') !== key) { await wait(500); return json({ error: 'key' }, 401); }
        let text = await req.text();
        const MAX = 1500000;
        if (text.length > MAX) text = '[... start of the log cut: it was ' + text.length + ' characters ...]\n' + text.slice(-MAX);
        const at = new Date().toISOString();
        await store.set(prefix + at, text, { metadata: { size: text.length } });
        const { blobs } = await store.list({ prefix });
        const keys = blobs.map((b) => b.key).sort();
        for (const k of keys.slice(0, Math.max(0, keys.length - 10))) await store.delete(k);
        return json({ ok: true, at });
      }
      if (req.method === 'GET') {
        const bad = await checkAccess(req, store); if (bad) return bad;
        const at = url.searchParams.get('at');
        if (at) {
          const text = await store.get(prefix + at.replace(/[^0-9TZ:.\-]/g, ''), { type: 'text' });
          if (text === null) return json({ error: 'not found' }, 404);
          return new Response(text, { headers: { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' } });
        }
        const { blobs } = await store.list({ prefix });
        const logs = blobs.map((b) => ({ at: b.key.slice(prefix.length) })).sort((a, b) => (a.at < b.at ? 1 : -1));
        return json({ logs });
      }
    }
    if (path === '/api/backup') {
      const id = cleanId(url.searchParams.get('id'));
      if (!id) return json({ error: 'id' }, 400);
      if (req.method === 'POST') {
        const key = process.env.STATUS_WRITE_KEY;
        if (!key || req.headers.get('x-kerma-key') !== key) { await wait(500); return json({ error: 'key' }, 401); }
        const bytes = await req.arrayBuffer();
        if (!bytes.byteLength) return json({ error: 'empty' }, 400);
        if (bytes.byteLength > BACKUP_MAX) return json({ error: 'too big' }, 413);
        const head = new Uint8Array(bytes, 0, 2);
        if (head[0] !== 0x50 || head[1] !== 0x4b) return json({ error: 'not a zip' }, 400);
        const entry = await saveBackup(store, id, bytes, req.headers.get('x-backup-sha'));
        return json({ ok: true, ...entry });
      }
      if (req.method === 'GET') {
        const bad = await checkAccess(req, store); if (bad) return bad;
        const day = cleanDay(url.searchParams.get('day'));
        if (day) return sendBackup(store, id, day);
        const index = (await store.get('bk-index', { type: 'json' })) || {};
        return json({ backups: index[id] || [] });
      }
    }
    if (path === '/api/backup-feed' && req.method === 'GET') {
      const key = process.env.BACKUP_KEY;
      if (!key) return json({ error: 'not-configured', msg: 'BACKUP_KEY is missing in Netlify' }, 503);
      if (req.headers.get('x-backup-key') !== key) { await wait(500); return json({ error: 'key' }, 401); }
      const id = cleanId(url.searchParams.get('id'));
      const day = cleanDay(url.searchParams.get('day'));
      if (id && day) return sendBackup(store, id, day);
      const index = (await store.get('bk-index', { type: 'json' })) || {};
      const backups = Object.entries(index).flatMap(([pc, list]) => list.map((b) => ({ id: pc, ...b })));
      return json({ now: new Date().toISOString(), backups });
    }
    if (path === '/api/alerts-test' && req.method === 'POST') {
      const bad = await checkAccess(req, store); if (bad) return bad;
      const sent = await notify('🧪 <b>Prueba de avisos</b> del panel de estado de Kerma. Si ves esto, funcionan.');
      return json({ ok: sent.length > 0, sent });
    }

    if (path === '/api/remote-key' && req.method === 'GET') {
      const wk = process.env.STATUS_WRITE_KEY;
      const byPc = wk && req.headers.get('x-kerma-key') === wk;
      if (!byPc) { const bad = await checkAccess(req, store); if (bad) return bad; }
      const remoteKey = process.env.KERMA_REMOTE_KEY;
      if (!remoteKey) return json({ error: 'not-configured', msg: 'KERMA_REMOTE_KEY is missing in Netlify' }, 503);
      return json({ remoteKey });
    }

    if (path === '/api/command') {
      const bad = await checkAccess(req, store); if (bad) return bad;
      const id = cleanId(url.searchParams.get('id'));
      if (!id) return json({ error: 'id' }, 400);
      if (req.method === 'POST') {
        const body = await req.json().catch(() => ({}));
        if (!ACTIONS.includes(body.action)) return json({ error: 'action' }, 400);
        const cmd = { action: body.action, id: Math.random().toString(36).slice(2, 10), at: new Date().toISOString() };
        await store.setJSON('cmd/' + id, cmd);
        return json({ ok: true, pending: cmd });
      }
      if (req.method === 'DELETE') { await store.delete('cmd/' + id); return json({ ok: true }); }
    }
    return json({ error: 'not found' }, 404);
  } catch (e) {
    return json({ error: String((e && e.message) || e) }, 500);
  }
};
