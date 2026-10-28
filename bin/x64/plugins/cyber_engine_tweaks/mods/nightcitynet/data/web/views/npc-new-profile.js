// npc-new-profile.js — the NPCs tab's NEW PROFILE and CORRECT (docs/design/panel-new-profile.md).
//
// NEW PROFILE lists the people around V; somebody with no sheet is GENERATED one from the body and the
// player's words (a sheet only: nobody is kept), somebody with a sheet is CORRECTED. A correction is shown as a diff and saved
// only on ACCEPT, through the same /api/npc/profile the EDIT button uses.
//
// Imports nothing from npcs.js: the tab hands in what to do when a sheet lands, so neither module cycles.
'use strict';

import { getJSON, postJSON } from '../core/api.js';
import { phaseSheet, pickedPhase, writePhase } from './npcPhases.js';

// The prose a correction may change; ProfileCorrect::Fields() on the DLL side.
export const FIELDS = ['age', 'gloss', 'backstory', 'personality', 'speaking_style', 'work_persona'];
export const MAX_DESCRIPTION = 1200;   // profile::kMaxDescription

const NEAR_EVERY_MS  = 1000;
const ASK_EVERY_MS   = 700;
const SHEET_EVERY_MS = 1500;
const SHEET_WAIT_MS  = 120000;   // a sheet the forge never writes (a dead model) stops being waited on
const FIX_EVERY_MS   = 1000;
const FIX_WAIT_MS    = 180000;

// What the dialog offers for one row of /api/profile/near: {mode: 'generate'|'correct'|null, why}.
export function actionFor(row) {
  if (!row) return { mode: null, why: 'pick somebody' };
  if (row.kind === 'machine') return { mode: null, why: 'a machine — a person\'s sheet does not fit them' };
  if (row.authored || row.sheet === 'file' || row.sheet === 'saved') return { mode: 'correct', why: '' };
  return { mode: 'generate', why: '' };
}

// One row's label: the name (or that it is still coming), how far, and what they already have.
export function describeRow(row) {
  const name = row.name || (row.pending ? '(being named…)' : row.npcId);
  const bits = [];
  if (typeof row.distM === 'number') bits.push(row.distM.toFixed(1) + ' m');
  if (row.kind === 'machine') bits.push('machine');
  else if (row.authored || row.sheet === 'file') bits.push('story character');
  else if (row.sheet === 'saved') bits.push('has a sheet');
  return bits.length ? name + ' · ' + bits.join(' · ') : name;
}

// The fields a correction is shown, off the sheet as the picked phase reads it.
export function proseOf(sheet) {
  const out = {};
  for (const f of FIELDS) {
    const v = sheet && sheet[f];
    if (typeof v === 'string' || (f === 'age' && Number.isInteger(v))) out[f] = v;
  }
  return out;
}

// The whole sheet ACCEPT posts: the phase written as EDIT writes it, and for a generated sheet the correction
// appended to _gen.corrections so the typed words can be read back later. A file's trail is its .bak.
export function acceptedSheet(profile, phase, fields, note) {
  const sheet = writePhase(profile, phase || '', fields);
  if (profile && profile._source === 'persisted_npcs') {
    const gen = (profile._gen && typeof profile._gen === 'object') ? { ...profile._gen } : {};
    const prior = Array.isArray(gen.corrections) ? gen.corrections : [];
    gen.corrections = [...prior, { at: note.at, description: note.description, changes: note.changes || '',
                                   fields: Object.keys(fields), phase: phase || '' }];
    sheet._gen = gen;
  }
  return sheet;
}

// ---------------------------------------------------------------------------------------------
// the dialog

let D = null;   // the open dialog, or null

const el = (tag, cls, text) => {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
};

function close() {
  if (!D) return;
  for (const t of D.timers) clearTimeout(t);
  D.gen++;
  D.root.remove();
  D = null;
}

function later(fn, ms) {
  const t = setTimeout(fn, ms);
  D.timers.push(t);
}

function say(text, bad) {
  D.status.textContent = text;
  D.status.classList.toggle('bad', !!bad);
}

function shell(title) {
  close();
  const root = el('div', 'npp-overlay');
  const card = el('div', 'npp-card');
  const head = el('div', 'npp-head');
  head.append(el('span', '', title));
  const x = el('button', 'npc-edit', 'CLOSE');
  x.type = 'button';
  x.onclick = () => close();
  head.append(x);
  const list = el('div', 'npp-list');
  const text = el('textarea', 'npp-text');
  text.maxLength = MAX_DESCRIPTION;
  text.placeholder = 'Who they are — "ex-Militech, runs a noodle cart now, owes the Tyger Claws"';
  const go = el('button', 'npc-edit', 'GENERATE');
  go.type = 'button';
  const status = el('span', 'npp-status');
  const bar = el('div', 'npp-bar');
  bar.append(go, status);
  const diff = el('div', 'npp-diff');
  card.append(head, list, text, bar, diff);
  root.append(card);
  document.body.append(root);
  D = { root, list, text, go, status, diff, timers: [], gen: 0, rows: [], picked: null, busy: false };
  return D;
}

// NEW PROFILE: the people around V, refreshed while the dialog is open.
export function openNew({ onDone }) {
  const d = shell('NEW PROFILE — somebody near V');
  d.onDone = onDone;
  d.go.disabled = true;
  d.go.onclick = () => submitPicked();
  say('reading who is near V…');
  pollNear(d.gen);
}

async function pollNear(gen) {
  if (!D || D.gen !== gen) return;
  let r;
  try { r = await getJSON('api/profile/near', { timeoutMs: 5000 }); } catch (e) { r = { ok: false, why: String(e.message || e) }; }
  if (!D || D.gen !== gen) return;
  if (!D.busy) {
    if (r && r.ok) {
      D.rows = Array.isArray(r.people) ? r.people : [];
      renderRows();
      if (!D.rows.length) say('nobody within 20 m of V');
      else if (!D.picked) say('pick somebody');
    } else {
      // The game thread fills this list; a snapshot that never came means no game or no fresh sweep.
      say((r && (r.why || r.error)) || (r && r.has === false ? 'no game running' : 'the list did not read'), true);
    }
  }
  later(() => pollNear(gen), NEAR_EVERY_MS);
}

function renderRows() {
  D.list.textContent = '';
  for (const row of D.rows) {
    const b = el('button', 'npp-row', describeRow(row));
    b.type = 'button';
    b.classList.toggle('on', !!(D.picked && D.picked.eid === row.eid));
    b.onclick = () => { if (!D.busy) pick(row); };
    D.list.append(b);
  }
  if (D.picked && !D.rows.some((r) => r.eid === D.picked.eid)) {
    D.picked = null;
    D.go.disabled = true;
    say('they walked out of range — pick again');
  }
}

function pick(row) {
  D.picked = row;
  const a = actionFor(row);
  D.go.textContent = a.mode === 'correct' ? 'CORRECT' : 'GENERATE';
  D.go.disabled = !a.mode;
  say(a.mode ? (a.mode === 'correct' ? 'they have a sheet — your words will correct it' : 'a new sheet from your words')
             : a.why, !a.mode);
  renderRows();
}

async function submitPicked() {
  const row = D.picked;
  const a = actionFor(row);
  const description = D.text.value.trim();
  if (!description) { say('write who they are first', true); return; }
  if (a.mode === 'correct') { await startCorrect(row.npcId, description); return; }
  if (a.mode !== 'generate') return;
  D.busy = true;
  D.go.disabled = true;
  say('asking…');
  const gen = D.gen;
  const r = await postJSON('api/profile/new', { eid: row.eid, npcId: row.npcId, description });
  if (!D || D.gen !== gen) return;
  if (!r || !r.ok) { D.busy = false; D.go.disabled = false; say((r && r.error) || 'refused', true); return; }
  // They had a sheet already (the talk trigger's): saved as it was, so the words correct it.
  if (r.had) { say('they had a sheet — correcting it…'); D.busy = false; await startCorrect(row.npcId, description); return; }
  pollAsk(gen, r.id, row.npcId, description);
}

async function pollAsk(gen, id, npcId, description) {
  if (!D || D.gen !== gen) return;
  let r;
  try { r = await getJSON('api/profile/new?id=' + encodeURIComponent(id), { timeoutMs: 5000 }); } catch (e) { r = null; }
  if (!D || D.gen !== gen) return;
  const state = r && r.state;
  if (state === 'refused') { D.busy = false; D.go.disabled = false; say(r.why || 'refused', true); return; }
  if (state === 'asked') { say('writing their sheet…'); waitSheet(gen, npcId, Date.now()); return; }
  later(() => pollAsk(gen, id, npcId, description), ASK_EVERY_MS);
}

// The forge writes the sheet on a worker: /api/npc answers once it is in the save.
async function waitSheet(gen, npcId, since) {
  if (!D || D.gen !== gen) return;
  let p = null;
  try { p = await getJSON('api/npc?id=' + encodeURIComponent(npcId), { timeoutMs: 5000 }); } catch (e) { p = null; }
  if (!D || D.gen !== gen) return;
  if (p && p.ok && typeof p.backstory === 'string' && p.backstory) {
    const done = D.onDone;
    close();
    if (done) done(npcId);
    return;
  }
  if (Date.now() - since > SHEET_WAIT_MS) {
    D.busy = false;
    say('no sheet after ' + Math.round(SHEET_WAIT_MS / 1000) + ' s — see [persona] in the brain log', true);
    return;
  }
  later(() => waitSheet(gen, npcId, since), SHEET_EVERY_MS);
}

// CORRECT from the detail card: the selected character's sheet, as the picked phase reads it.
export function openCorrect({ npcId, profile, phase, onDone }) {
  const d = shell('CORRECT — ' + ((profile && profile.name) || npcId));
  d.onDone = onDone;
  d.list.hidden = true;
  d.go.textContent = 'CORRECT';
  d.go.onclick = () => {
    const description = d.text.value.trim();
    if (!description) { say('write what is true about them first', true); return; }
    startCorrect(npcId, description, profile, phase);
  };
  say('your words change only what they contradict or add');
}

async function startCorrect(npcId, description, profile, phase) {
  D.busy = true;
  D.go.disabled = true;
  D.diff.textContent = '';
  const gen = D.gen;
  let p = profile;
  if (!p) {
    try { p = await getJSON('api/npc?id=' + encodeURIComponent(npcId)); } catch (e) { p = null; }
    if (!D || D.gen !== gen) return;
    if (!p || !p.ok) { D.busy = false; D.go.disabled = false; say('their sheet did not read', true); return; }
  }
  const ph = phase !== undefined ? phase : pickedPhase(npcId, p);
  const shown = phaseSheet(p, ph).sheet;
  say('asking the model for a correction…');
  const r = await postJSON('api/profile/correct', { npcId, name: shown.name || npcId, description, prose: proseOf(shown) });
  if (!D || D.gen !== gen) return;
  if (!r || !r.ok) { D.busy = false; D.go.disabled = false; say((r && r.error) || 'refused', true); return; }
  pollFix(gen, r.id, { npcId, description, profile: p, phase: ph }, Date.now());
}

async function pollFix(gen, id, job, since) {
  if (!D || D.gen !== gen) return;
  let r;
  try { r = await getJSON('api/profile/correct?id=' + encodeURIComponent(id), { timeoutMs: 5000 }); } catch (e) { r = null; }
  if (!D || D.gen !== gen) return;
  if (r && r.state === 'failed') { D.busy = false; D.go.disabled = false; say(r.why || 'the correction failed', true); return; }
  if (r && r.state === 'done') { showProposal(job, r); return; }
  if (Date.now() - since > FIX_WAIT_MS) { D.busy = false; D.go.disabled = false; say('no answer from the model', true); return; }
  later(() => pollFix(gen, id, job, since), FIX_EVERY_MS);
}

function showProposal(job, r) {
  const fields = (r.fields && typeof r.fields === 'object') ? r.fields : {};
  const keys = Object.keys(fields);
  D.diff.textContent = '';
  if (!keys.length) {
    D.busy = false;
    D.go.disabled = false;
    say(r.changes || 'nothing to change');
    return;
  }
  say(r.changes || 'proposed');
  for (const k of keys) {
    const row = el('div', 'npp-field');
    row.append(el('h3', '', k));
    const before = r.before && r.before[k] !== undefined && r.before[k] !== null ? String(r.before[k]) : '(none)';
    row.append(el('div', 'npp-before', before), el('div', 'npp-after', String(fields[k])));
    D.diff.append(row);
  }
  const accept = el('button', 'npc-edit', 'ACCEPT');
  const discard = el('button', 'npc-edit', 'DISCARD');
  accept.type = discard.type = 'button';
  const bar = el('div', 'npp-bar');
  bar.append(accept, discard);
  D.diff.append(bar);
  discard.onclick = () => { D.diff.textContent = ''; D.busy = false; D.go.disabled = false; say('discarded — nothing saved'); };
  accept.onclick = async () => {
    accept.disabled = discard.disabled = true;
    const sheet = acceptedSheet(job.profile, job.phase, fields,
                                { at: new Date().toISOString(), description: job.description, changes: r.changes });
    const gen = D.gen;
    const w = await postJSON('api/npc/profile', { npcId: job.npcId, profile: sheet });
    if (!D || D.gen !== gen) return;
    if (w && w.ok) { const done = D.onDone; close(); if (done) done(job.npcId); return; }
    accept.disabled = discard.disabled = false;
    say(((w && w.error) || 'the save was refused') + (w && Array.isArray(w.missing) ? ' (' + w.missing.join(', ') + ')' : ''), true);
  };
}
