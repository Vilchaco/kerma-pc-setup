// Kerma PC Setup - avisos del panel de estado (Telegram ahora, Slack despues).
// Cada 5 minutos revisa lo que han reportado los PCs y avisa SOLO cuando algo cambia:
// una vez al fallar y otra al arreglarse. Estado en Blobs (store "kerma-status", alerts/state).
//   Envs: TELEGRAM_BOT_TOKEN + TELEGRAM_CHAT_ID  y/o  SLACK_WEBHOOK_URL. Sin ninguno, no hace nada.
//   POST /api/alerts-test (x-pin) -> manda un mensaje de prueba.
// Que avisa:
//   - una app que debe estar abierta lleva cerrada 10 min (o el vigilante del PC no pudo abrirla)
//   - el vigilante del PC reabrio una app (informativo)
//   - un PC deja de reportar mas de 15 min
//   - el reloj se desvia mas de 2 s
//   - la temperatura del CPU alcanza ALERT_CPU_TEMP_C (85 C por defecto)
//   - una app de una sola copia (OBS) abierta dos veces
//   - audio de la mesa (setup 5.24+): Mic Dealer borrado, silenciado, sin escucha o sin filtro de ruido,
//     y la Scarlett desconectada
import { getStore } from '@netlify/blobs';
import { storeName, isProduction } from '../shared/environment.mjs';
import { notify } from '../shared/notify.mjs';

export const config = { schedule: '*/5 * * * *' };

const PANEL = 'https://kermasetup.netlify.app/estado';
const OFFLINE_MIN = 15;
const APP_MIN = 10;
const BOOT_GRACE_MIN = 3;
const CLOCK_S = 2;
const configuredCpuLimit = Number(process.env.ALERT_CPU_TEMP_C);
const CPU_LIMIT_C = configuredCpuLimit > 0 && configuredCpuLimit <= 150 ? configuredCpuLimit : 85;
const CPU_RECOVERY_C = CPU_LIMIT_C - 5;
const CPU_WAIT_MIN = 5;
const degrees = new Intl.NumberFormat('es-MX', { style: 'unit', unit: 'celsius', maximumFractionDigits: 1 });

const esc = (s) => String(s ?? '').replace(/[&<>]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' }[c]));
const hhmm = (iso) => {
  const d = new Date(iso);
  const t = d.toLocaleTimeString('es-MX', { hour: '2-digit', minute: '2-digit', timeZone: 'America/Monterrey' });
  return Date.now() - d > 12 * 3600000 ? d.toLocaleDateString('es-MX', { day: 'numeric', month: 'short', timeZone: 'America/Monterrey' }) + ' ' + t : t;
};
// PCs que no estan en produccion (env ALERT_IGNORE=BJ03,BJ04): no avisan
const ignored = () => String(process.env.ALERT_IGNORE || '').split(',').map((x) => x.trim().toUpperCase()).filter(Boolean);

// problemas actuales de un PC: { clave: { text, since } }
function problems(p, now) {
  const out = {};
  const name = p.label || p.id;
  const ageMin = (now - new Date(p.received_at)) / 60000;
  if (ageMin > OFFLINE_MIN) {
    out.off = { text: `🔌 <b>${esc(name)}</b>: sin reportar desde las ${hhmm(p.received_at)} (apagado o sin red)`, ok: `✅ <b>${esc(name)}</b>: vuelve a reportar` };
    return out;   // lo demas son datos viejos
  }
  const bootMin = p.windows && p.windows.boot_time ? (new Date(p.received_at) - new Date(p.windows.boot_time)) / 60000 : 99;
  // en mantenimiento (desde el panel) las apps cerradas no avisan
  const maint = p.watchdog_paused_until && new Date(p.watchdog_paused_until) > now;
  if (bootMin >= BOOT_GRACE_MIN && p.user && !maint) {
    for (const a of p.apps || []) {
      if (a.autostart && a.installed && a.running === false) {
        out['app:' + a.name] = { text: `🔴 <b>${esc(name)}</b>: <b>${esc(a.name)}</b> cerrada`, ok: `✅ <b>${esc(name)}</b>: ${esc(a.name)} vuelve a estar abierta`, wait: APP_MIN };
      }
    }
  }
  // OBS abierto dos veces: el audio sale doble. Se avisa ya (sin esperar)
  for (const a of p.apps || []) {
    if (a.running === true && a.instances > 1) {
      out['dup:' + a.name] = { text: `🔴 <b>${esc(name)}</b>: <b>${esc(a.name)}</b> abierto ${a.instances} veces (audio doble): cierra una copia`, ok: `✅ <b>${esc(name)}</b>: ${esc(a.name)} vuelve a estar abierto una sola vez` };
    }
  }
  // Audio de la mesa (setup 5.24+): solo fallos seguros, nunca "esta callado" (Fran, 3-dic:
  // el silencio se ve en el panel hasta tener datos reales). Fuera de mantenimiento y con 5 min
  // de espera (dos reportes seguidos), para no avisar mientras un tecnico toca OBS.
  if (!maint && bootMin >= BOOT_GRACE_MIN) {
    const o = p.obs;
    const m = o && o.state === 'ok' ? o.mic : null;
    if (o && o.state === 'ok' && m && m.exists === false) {
      out['obs-mic'] = { text: `🎙️ <b>${esc(name)}</b>: en OBS no está la fuente <b>${esc(m.name || 'Mic Dealer')}</b> (la mesa no tiene micro)`, ok: `✅ <b>${esc(name)}</b>: la fuente del micro vuelve a estar en OBS`, wait: 5 };
    } else if (m && m.exists) {
      if (m.muted === true) out['obs-mute'] = { text: `🔇 <b>${esc(name)}</b>: <b>${esc(m.name)}</b> silenciado en OBS`, ok: `✅ <b>${esc(name)}</b>: ${esc(m.name)} ya no está silenciado`, wait: 5 };
      if (m.monitor === 'OBS_MONITORING_TYPE_NONE') out['obs-monitor'] = { text: `🔈 <b>${esc(name)}</b>: a <b>${esc(m.name)}</b> le han quitado la escucha en OBS (no sale por la Scarlett)`, ok: `✅ <b>${esc(name)}</b>: ${esc(m.name)} vuelve a salir por la Scarlett`, wait: 5 };
      if (Array.isArray(m.filters)) {
        const dn = m.filters.filter((f) => f.kind === 'atkaudio_plugin_host');
        if (!dn.some((f) => f.enabled)) out['obs-denoiser'] = { text: `🎚️ <b>${esc(name)}</b>: el filtro de ruido de <b>${esc(m.name)}</b> ${dn.length ? 'está apagado' : 'no está'} en OBS`, ok: `✅ <b>${esc(name)}</b>: filtro de ruido otra vez encendido`, wait: 5 };
      }
    }
    if (p.expect && p.expect.scarlett && Array.isArray(p.focusrite) && p.focusrite.length === 0) {
      out.scarlett = { text: `🎚️ <b>${esc(name)}</b>: la Scarlett no está conectada (Windows no la ve)`, ok: `✅ <b>${esc(name)}</b>: Scarlett conectada otra vez`, wait: 5 };
    }
  }
  const off = p.clock && p.clock.offset_s;
  if (typeof off === 'number' && Math.abs(off) > CLOCK_S) {
    out.clock = { text: `🕒 <b>${esc(name)}</b>: reloj desfasado ${off > 0 ? '+' : ''}${off.toFixed(2)} s`, ok: `✅ <b>${esc(name)}</b>: reloj otra vez en hora`, wait: 5 };
  }
  for (const w of p.watchdog_failed || []) {
    out['wdfail:' + w] = { text: `🔴 <b>${esc(name)}</b>: el vigilante NO consigue abrir <b>${esc(w)}</b>`, ok: `✅ <b>${esc(name)}</b>: ${esc(w)} abierta otra vez` };
  }
  return out;
}

export default async (req) => {
  const store = getStore({ name: storeName(), consistency: 'strong' });
  if (!isProduction()) return; // entorno de pruebas: nunca avisar a los canales reales
  if (!(process.env.TELEGRAM_BOT_TOKEN && process.env.TELEGRAM_CHAT_ID) && !process.env.SLACK_WEBHOOK_URL) return;
  const now = new Date();
  const state = (await store.get('alerts/state', { type: 'json' })) || { open: {}, seen: {}, events: {} };
  const first = !state.started;
  const { blobs } = await store.list({ prefix: 'pc/' });
  const pcs = (await Promise.all(blobs.map((b) => store.get(b.key, { type: 'json' })))).filter(Boolean);
  const msgs = [];
  const current = {};
  const recoveredCpu = new Map();
  const skip = ignored();
  for (const p of pcs) {
    if (skip.includes(String(p.id).toUpperCase())) continue;
    const probs = problems(p, now);
    const temperature = p.hardware?.cpu_package_temperature_c;
    const cpuKey = p.id + '|cpu-temperature';
    if (!probs.off && Number.isFinite(temperature) && temperature >= -40 && temperature <= 150 &&
        now - new Date(p.received_at) <= OFFLINE_MIN * 60000) {
      if (temperature >= CPU_LIMIT_C || (state.open[cpuKey] && temperature > CPU_RECOVERY_C)) {
        probs['cpu-temperature'] = {
          text: `🌡️ <b>${esc(p.label || p.id)}</b>: temperatura del CPU a ${degrees.format(temperature)} (umbral ${degrees.format(CPU_LIMIT_C)})`,
          wait: CPU_WAIT_MIN,
        };
      } else if (temperature <= CPU_RECOVERY_C) {
        recoveredCpu.set(cpuKey, `✅ <b>${esc(p.label || p.id)}</b>: temperatura del CPU a ${degrees.format(temperature)}`);
      }
    }
    for (const [k, v] of Object.entries(probs)) {
      const key = p.id + '|' + k;
      current[key] = v;
      if (!state.seen[key]) state.seen[key] = now.toISOString();
      const waited = (now - new Date(state.seen[key])) / 60000;
      const hasNewReading = k !== 'cpu-temperature' || new Date(p.received_at) > new Date(state.seen[key]);
      if (!state.open[key] && hasNewReading && waited >= (v.wait || 0)) {
        state.open[key] = { at: now.toISOString(), ok: v.ok };
        msgs.push(v.text + (v.wait ? ` (desde las ${hhmm(state.seen[key])})` : ''));
      }
    }
    // reaperturas hechas por el vigilante del PC (una vez cada una)
    for (const e of p.watchdog || []) {
      const key = p.id + '|wd|' + e.app + '|' + e.at;
      if (state.events[key]) continue;
      state.events[key] = now.toISOString();
      if (!first) msgs.push(`🛠 <b>${esc(p.label || p.id)}</b>: ${esc(e.app)} estaba cerrada; el vigilante la ha vuelto a abrir (${hhmm(e.at)})`);
    }
  }
  for (const key of Object.keys(state.seen)) if (!current[key]) delete state.seen[key];
  for (const [key, o] of Object.entries(state.open)) {
    if (current[key]) continue;
    if (key.endsWith('|cpu-temperature')) {
      if (!recoveredCpu.has(key)) continue;
      msgs.push(recoveredCpu.get(key));
    } else if (o.ok) {
      msgs.push(o.ok);
    }
    delete state.open[key];
  }
  // eventos viejos fuera (48 h)
  for (const [k, at] of Object.entries(state.events)) if (now - new Date(at) > 48 * 3600000) delete state.events[k];

  if (first) {
    state.started = now.toISOString();
    const lines = msgs.length ? '\n\nAhora mismo:\n' + msgs.join('\n') : '\n\nAhora mismo todo está bien.';
    await notify(`🔔 <b>Avisos de Kerma activados</b> (${pcs.length} PCs).${lines}\n\n<a href="${PANEL}">Panel de estado</a>`);
  } else if (msgs.length) {
    await notify(msgs.join('\n') + `\n\n<a href="${PANEL}">Panel de estado</a>`);
  }
  await store.setJSON('alerts/state', state);
};
