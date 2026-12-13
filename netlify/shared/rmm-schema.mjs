// Kerma RMM H0: esquemas y reglas de validacion (manifiesto v3, resultado).
// Logica pura, sin dependencias: la usan el servidor y las pruebas; el agente PowerShell
// implementa las mismas reglas (docs/kerma-rmm-diseno.md, seccion 10).

// Registro de acciones: tipo -> nivel de firma y campos permitidos en params.
export const ACTION_TYPES = {
  'wallpaper-template': { level: 1, params: ['version', 'assetUrl', 'sha256'] },
  'streamdeck-layout': { level: 1, params: ['profile', 'moves'] },
  'status-collector': { level: 2, params: ['version', 'assetUrl', 'sha256'] },
  'datalogic-bridge': { level: 2, params: ['version', 'assetUrl', 'sha256'] },
  'software-install': { level: 2, params: ['name', 'version', 'assetUrl', 'sha256', 'detect', 'silentArgs'] },
  'software-remove': { level: 2, params: ['name', 'detect', 'uninstall'] },
  'setup-action': { level: 2, params: ['name', 'mode', 'args'] },
  'network-change': { level: 3, params: ['name', 'args', 'confirmWithinSeconds'] },
  'remote-access-change': { level: 3, params: ['name', 'args', 'confirmWithinSeconds'] },
};
export const RUN_AS = ['system', 'operator'];
export const MAX_ACTIONS = 10;
export const MAX_VALIDITY_MS = 30 * 24 * 3600 * 1000;
const SHA256 = /^[A-F0-9]{64}$/;
const ID = /^[A-Za-z0-9._-]{1,64}$/;
const PC_KEY = /^[A-Z0-9]{2,16}$/;

const isObj = (v) => v && typeof v === 'object' && !Array.isArray(v);

export function manifestLevel(manifest) {
  let level = 1;
  for (const a of manifest.actions || []) level = Math.max(level, ACTION_TYPES[a.type]?.level || 3);
  return level;
}

// Valida un manifiesto v3 YA verificado por firma. Devuelve lista de errores (vacia = valido).
export function validateManifestV3(m, now = Date.now()) {
  const e = [];
  if (!isObj(m)) return ['manifest must be an object'];
  const allowed = ['schema', 'id', 'sequence', 'issuedAt', 'expiresAt', 'level', 'target', 'actions'];
  for (const k of Object.keys(m)) if (!allowed.includes(k)) e.push(`unknown field: ${k}`);
  if (m.schema !== 3) e.push('schema must be 3');
  if (!ID.test(m.id || '')) e.push('id invalid');
  if (!Number.isSafeInteger(m.sequence) || m.sequence < 1) e.push('sequence must be a positive integer');
  const issued = Date.parse(m.issuedAt), expires = Date.parse(m.expiresAt);
  if (!Number.isFinite(issued) || !Number.isFinite(expires)) e.push('issuedAt/expiresAt must be ISO dates');
  else {
    if (expires <= issued) e.push('expiresAt must be after issuedAt');
    if (expires - issued > MAX_VALIDITY_MS) e.push('validity exceeds 30 days');
    if (issued > now + 5 * 60 * 1000) e.push('issuedAt is in the future');
    if (expires <= now) e.push('manifest expired');
  }
  const t = m.target;
  if (!isObj(t)) e.push('target required');
  else {
    const keys = Object.keys(t);
    if (keys.length !== 1 || !['pcs', 'group', 'ring'].includes(keys[0])) e.push('target must have exactly one of pcs|group|ring');
    else if (keys[0] === 'pcs') {
      if (!Array.isArray(t.pcs) || t.pcs.length < 1 || t.pcs.length > 50 || !t.pcs.every((k) => PC_KEY.test(k))) e.push('target.pcs invalid');
    } else if (!ID.test(t[keys[0]] || '')) e.push(`target.${keys[0]} invalid`);
  }
  if (!Array.isArray(m.actions) || m.actions.length < 1 || m.actions.length > MAX_ACTIONS) e.push(`actions must be 1..${MAX_ACTIONS}`);
  else {
    const ids = new Set();
    for (const a of m.actions) {
      if (!isObj(a)) { e.push('action must be an object'); continue; }
      for (const k of Object.keys(a)) if (!['id', 'type', 'runAs', 'params', 'contentSha256', 'dependsOn'].includes(k)) e.push(`action ${a.id}: unknown field ${k}`);
      if (!ID.test(a.id || '') || ids.has(a.id)) e.push(`action id invalid or duplicate: ${a.id}`);
      ids.add(a.id);
      const def = ACTION_TYPES[a.type];
      if (!def) { e.push(`action ${a.id}: unknown type ${a.type}`); continue; }
      if (!RUN_AS.includes(a.runAs)) e.push(`action ${a.id}: runAs invalid`);
      if (!isObj(a.params)) e.push(`action ${a.id}: params required`);
      else for (const k of Object.keys(a.params)) if (!def.params.includes(k)) e.push(`action ${a.id}: param not allowed: ${k}`);
      // Cierra el punto abierto "mismo version, contenido distinto": todo contenido lleva su hash firmado.
      if (a.params?.assetUrl !== undefined) {
        if (!SHA256.test(a.params.sha256 || '')) e.push(`action ${a.id}: params.sha256 required for assetUrl`);
        try {
          const u = new URL(a.params.assetUrl);
          if (u.protocol !== 'https:') e.push(`action ${a.id}: assetUrl must be https`);
          if (u.hostname === 'raw.githubusercontent.com' && !/^\/[^/]+\/[^/]+\/[a-f0-9]{40}\//.test(u.pathname)) e.push(`action ${a.id}: raw asset must be pinned to a 40-char commit`);
        } catch { e.push(`action ${a.id}: assetUrl invalid`); }
      }
      if (a.contentSha256 !== undefined && !SHA256.test(a.contentSha256)) e.push(`action ${a.id}: contentSha256 invalid`);
      if (a.dependsOn !== undefined && (!Array.isArray(a.dependsOn) || a.dependsOn.some((d) => !ids.has(d)))) e.push(`action ${a.id}: dependsOn must reference earlier actions`);
      if (def.level === 3 && !Number.isInteger(a.params?.confirmWithinSeconds)) e.push(`action ${a.id}: level 3 requires params.confirmWithinSeconds (confirm or revert)`);
    }
    if (e.length === 0 && m.level !== manifestLevel(m)) e.push(`level must equal computed level ${manifestLevel(m)}`);
  }
  return e;
}

// Decide si un PC debe aplicar un manifiesto: destino, secuencia (repeticion) y pertenencia.
export function shouldApply(m, pc, lastSequence) {
  const t = m.target;
  const targeted = t.pcs ? t.pcs.includes(pc.key) : t.group ? (pc.groups || []).includes(t.group) : (pc.rings || []).includes(t.ring);
  if (!targeted) return { apply: false, reason: 'not-targeted' };
  if (m.sequence <= lastSequence) return { apply: false, reason: 'replay-or-old' };
  return { apply: true };
}

export const RESULT_STATUS = ['applied', 'unchanged', 'failed', 'rolled-back', 'skipped', 'pending-confirm'];

// Resultado por accion que el agente envia al panel.
export function validateResult(r) {
  const e = [];
  if (!isObj(r)) return ['result must be an object'];
  if (!PC_KEY.test(r.pc || '')) e.push('pc invalid');
  if (!ID.test(r.manifestId || '')) e.push('manifestId invalid');
  if (!Number.isSafeInteger(r.sequence) || r.sequence < 1) e.push('sequence invalid');
  if (!Array.isArray(r.signers) || r.signers.some((s) => !/^[A-F0-9]{40}$/.test(s))) e.push('signers must be thumbprints');
  if (!Array.isArray(r.actions) || r.actions.length < 1 || r.actions.length > MAX_ACTIONS) e.push('actions invalid');
  else for (const a of r.actions) {
    if (!ID.test(a.id || '')) e.push('action id invalid');
    if (!RESULT_STATUS.includes(a.status)) e.push(`action ${a.id}: status invalid`);
    if (!Number.isFinite(a.durationMs) || a.durationMs < 0) e.push(`action ${a.id}: durationMs invalid`);
    if (a.appliedSha256 !== undefined && !SHA256.test(a.appliedSha256)) e.push(`action ${a.id}: appliedSha256 invalid`);
    if (a.message !== undefined && String(a.message).length > 500) e.push(`action ${a.id}: message too long`);
  }
  return e;
}
