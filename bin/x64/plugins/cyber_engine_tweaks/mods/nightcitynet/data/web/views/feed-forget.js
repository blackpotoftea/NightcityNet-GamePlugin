// feed-forget.js — the event feed's delete: a turn's stored rows, on its turn-end row.
// docs/design/npc-memory-panel.md §4c. The delete itself is /api/npc/forget (§4b).
'use strict';

import { postJSON } from '../core/api.js';

const PART_LABEL = { reply: 'the reply', v: "V's line", timeskip: 'the time skip' };
// A `stored` and its turn end arrive seconds apart, either order; request ids repeat across sessions.
const PAIR_MAX_GAP_MS = 180000;
const PENDING_MAX = 32;
const pending = new Map();   // requestId|npcId -> the `stored` frame that beat its turn end

const keyOf = (m) => `${m.requestId}|${m.npcId || ''}`;
const near = (a, b) => !(a.ts && b.ts) || Math.abs(a.ts - b.ts) <= PAIR_MAX_GAP_MS;
// A cut-off turn ends with `turnEnd` and no `done`; a completed one sends both, and the delete goes on `done`.
const isTurnEnd = (m) => m.type === 'done' || (m.type === 'turnEnd' && m.why !== 'completed');

// A `stored` frame: onto the newest unclaimed turn end it belongs to, else held for it. The entry it
// landed on, so the caller can redraw that row; null when held.
export function attachStored(m, events) {
  if (!Array.isArray(m.rows) || !m.rows.length) return null;
  const k = keyOf(m);
  const e = events.find((x) => isTurnEnd(x.m) && keyOf(x.m) === k);
  if (e && !e.stored && near(e.m, m)) { e.stored = m.rows; return e; }
  if (pending.size >= PENDING_MAX) pending.delete(pending.keys().next().value);
  pending.set(k, m);
  return null;
}

// A turn end just arrived: takes a `stored` held for it.
export function claimStored(e) {
  if (!isTurnEnd(e.m)) return;
  const k = keyOf(e.m);
  const held = pending.get(k);
  if (!held) return;
  pending.delete(k);
  if (near(e.m, held)) e.stored = held.rows;
}

export function forgetSummary(r, asked) {
  const deleted = (r.lines && Array.isArray(r.lines.deleted)) ? r.lines.deleted.length : 0;
  const refused = (r.lines && Array.isArray(r.lines.refused)) ? r.lines.refused : [];
  let s = `deleted ${deleted} of ${asked}`;
  if (refused.length) s += ' — refused: ' + refused.map((x) => `${x.npcId} #${x.id}: ${x.error}`).join('; ');
  return s;
}

function select(cls, options) {
  const sel = document.createElement('select');
  sel.className = cls;
  for (const [value, label] of options) {
    const o = document.createElement('option');
    o.value = value; o.textContent = label;
    sel.append(o);
  }
  sel.value = options[0][0];
  return sel;
}

const RECENT = [[30, '30s'], [60, '1m'], [300, '5m']];
const ARM_MS = 20000;   // an armed delete left alone goes back to a count

// "last 30s / 1m / 5m" + delete: the first click counts what is in the window, the second deletes it --
// every line any NPC stored in that time, not only what this page saw.
export function wireForgetRecent(host) {
  if (!host) return;
  const win = select('ev-forget-window', RECENT.map(([s, label]) => [String(s), `last ${label}`]));
  const btn = document.createElement('button');
  btn.type = 'button';
  const said = document.createElement('span');
  said.className = 'ev-forget-said';
  let armed = false;
  let sinceTs = 0;   // the count's cut-off: the delete removes what was counted, not a window that moved on
  let timer = null;
  const disarm = () => {
    armed = false; btn.className = 'ev-forget-del'; btn.textContent = 'delete';
    if (timer) { clearTimeout(timer); timer = null; }
  };
  disarm();
  win.onchange = () => { disarm(); said.textContent = ''; };
  const post = async (body) => {
    try { return await postJSON('api/npc/forget-recent', body); }
    catch (err) { return { error: String((err && err.message) || err) }; }
  };
  btn.onclick = async () => {
    const seconds = Number(win.value);
    const label = (RECENT.find(([s]) => s === seconds) || [0, ''])[1];
    if (!armed) {
      const r = await post({ seconds, countOnly: true });
      if (!r || r.error) { said.textContent = 'cannot count: ' + ((r && r.error) || 'no answer'); return; }
      if (!r.lines) { said.textContent = `nothing stored in the last ${label}`; return; }
      armed = true;
      sinceTs = r.sinceTs;
      btn.className = 'ev-forget-del armed';
      btn.textContent = 'REALLY DELETE?';
      said.textContent = `${r.lines} line(s) from ${r.people.length} people, cannot be undone`;
      timer = setTimeout(() => { disarm(); said.textContent = ''; }, ARM_MS);
      return;
    }
    disarm();
    const r = await post({ seconds, sinceTs });
    said.textContent = (!r || r.error) ? 'not deleted: ' + ((r && r.error) || 'no answer')
                                       : `deleted ${r.lines} line(s) from ${r.people.length} people`;
  };
  host.append(win, btn, said);
}

// What to delete and from whom, then two clicks. Null when the turn stored nothing we know of.
export function forgetControl(e) {
  const rows = Array.isArray(e.stored) ? e.stored : [];
  if (!rows.length) return null;
  const box = document.createElement('span');
  box.className = 'ev-forget';
  if (e.forgot) { box.textContent = e.forgot; return box; }

  const parts = [...new Set(rows.map((r) => r.part))];
  const part = select('ev-forget-part', [['*', parts.length > 1 ? 'all lines' : (PART_LABEL[parts[0]] || parts[0])],
    ...(parts.length > 1 ? parts.map((p) => [p, PART_LABEL[p] || p]) : [])]);
  const owners = new Map();
  for (const r of rows) if (!owners.has(r.key)) owners.set(r.key, r.who || r.key);
  const owner = select('ev-forget-owner', [['*', `everyone (${owners.size})`], ...owners]);
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'vbtn danger';
  btn.textContent = 'DELETE';
  const said = document.createElement('span');
  said.className = 'ev-forget-said';

  const picked = () => rows.filter((r) => (part.value === '*' || r.part === part.value)
                                       && (owner.value === '*' || r.key === owner.value));
  let armed = false;
  const disarm = () => { armed = false; btn.className = 'vbtn danger'; btn.textContent = 'DELETE'; said.textContent = ''; };
  part.onchange = disarm;
  owner.onchange = disarm;
  btn.onclick = async () => {
    const lines = picked();
    if (!lines.length) { said.textContent = 'nothing stored matches'; return; }
    if (!armed) {
      armed = true;
      btn.className = 'vbtn armed';
      btn.textContent = 'REALLY DELETE?';
      said.textContent = `${lines.length} line(s), cannot be undone`;
      return;
    }
    btn.disabled = true;
    let r;
    try { r = await postJSON('api/npc/forget', { lines: lines.map((x) => ({ npcId: x.key, id: x.id })) }); }
    catch (err) { r = { error: String((err && err.message) || err) }; }
    btn.disabled = false;
    if (!r || r.error || !r.lines) { disarm(); said.textContent = 'not deleted: ' + ((r && r.error) || 'no answer'); return; }
    // A row already gone (deleted elsewhere) is refused with "no line #": drop it rather than offer it forever.
    const gone = new Set([...(r.lines.deleted || []),
      ...(r.lines.refused || []).filter((x) => String(x.error || '').startsWith('no line #')).map((x) => x.id)]);
    e.stored = rows.filter((x) => !gone.has(x.id));
    const s = forgetSummary(r, lines.length);
    if (!e.stored.length) { e.forgot = s; box.textContent = s; return; }
    // Rebuilt for what is left; the answer is shown once by the new control.
    e.lastSaid = s;
    box.replaceWith(forgetControl(e));
  };
  if (e.lastSaid) { said.textContent = e.lastSaid; e.lastSaid = ''; }
  box.append(part, owner, btn, said);
  return box;
}
