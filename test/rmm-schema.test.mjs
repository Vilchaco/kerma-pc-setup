import test from 'node:test';
import assert from 'node:assert/strict';
import { validateManifestV3, shouldApply, validateResult, manifestLevel } from '../netlify/shared/rmm-schema.mjs';

const now = Date.parse('2026-12-13T12:00:00Z');
const H = 'A'.repeat(64);
const base = () => ({
  schema: 3, id: 'm-001', sequence: 5, issuedAt: '2026-12-13T11:00:00Z', expiresAt: '2026-12-20T11:00:00Z', level: 1,
  target: { pcs: ['SBX01'] },
  actions: [{ id: 'wp', type: 'wallpaper-template', runAs: 'operator', params: { version: '5.24.20', assetUrl: 'https://example.com/a.jpg', sha256: H } }],
});

test('valid manifest', () => assert.deepEqual(validateManifestV3(base(), now), []));
test('expired', () => { const m = base(); m.expiresAt = '2026-12-13T11:30:00Z'; assert.match(validateManifestV3(m, now).join(), /expired/); });
test('validity too long', () => { const m = base(); m.expiresAt = '2027-03-01T00:00:00Z'; assert.match(validateManifestV3(m, now).join(), /30 days/); });
test('unknown field and type', () => {
  const m = base(); m.extra = 1; m.actions[0].type = 'run-anything';
  assert.match(validateManifestV3(m, now).join(), /unknown field: extra[\s\S]*unknown type/);
});
test('asset needs sha256 and pinned raw commit', () => {
  const m = base(); delete m.actions[0].params.sha256; m.actions[0].params.assetUrl = 'https://raw.githubusercontent.com/o/r/refs/heads/main/x';
  const r = validateManifestV3(m, now).join();
  assert.match(r, /sha256 required/); assert.match(r, /pinned/);
});
test('level must match computed', () => {
  const m = base(); m.actions[0].type = 'datalogic-bridge'; assert.equal(manifestLevel(m), 2);
  assert.match(validateManifestV3(m, now).join(), /level must equal computed level 2/);
  m.level = 2; assert.deepEqual(validateManifestV3(m, now), []);
});
test('level 3 requires confirm-or-revert', () => {
  const m = base(); m.level = 3; m.actions = [{ id: 'n', type: 'network-change', runAs: 'system', params: { name: 'ip', args: {} } }];
  assert.match(validateManifestV3(m, now).join(), /confirmWithinSeconds/);
});
test('target exactly one selector', () => {
  const m = base(); m.target = { pcs: ['SBX01'], group: 'sandbox' }; assert.match(validateManifestV3(m, now).join(), /exactly one/);
});
test('wrong target, replay and old sequence', () => {
  const m = base();
  assert.equal(shouldApply(m, { key: 'OTHER' }, 0).reason, 'not-targeted');
  assert.equal(shouldApply(m, { key: 'SBX01' }, 5).reason, 'replay-or-old');
  assert.equal(shouldApply(m, { key: 'SBX01' }, 4).apply, true);
  m.target = { group: 'sandbox' }; assert.equal(shouldApply(m, { key: 'SBX01', groups: ['sandbox'] }, 0).apply, true);
});
test('result validation', () => {
  const ok = { pc: 'SBX01', manifestId: 'm-001', sequence: 5, signers: ['C23E96CC85010E648C0DF8B400619D5E5FD5ADCC'], actions: [{ id: 'wp', status: 'applied', durationMs: 120, appliedSha256: H }] };
  assert.deepEqual(validateResult(ok), []);
  assert.match(validateResult({ ...ok, actions: [{ id: 'wp', status: 'weird', durationMs: -1 }] }).join(), /status invalid[\s\S]*durationMs/);
});
