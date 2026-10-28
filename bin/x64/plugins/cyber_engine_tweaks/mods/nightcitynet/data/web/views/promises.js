// promises.js — AI > Promises: every open promise V has with anyone, soonest first.
// /api/promises reads the store's in-memory schedule; docs/design/conversation-events.md §10.
//
// The server cannot read the game clock, so nothing here says "in 2 hours" -- times are clock times.
'use strict';

import { $, set } from '../core/dom.js';
import { getJSON } from '../core/api.js';

const POLL_MS = 5000;

const P = { timer: null, busy: false, doc: null, err: '' };

export const MARKUP = `
      <div class="card grow">
        <div class="card-head">
          <span>PROMISES</span>
          <span class="right" id="pr-health"></span>
          <button id="pr-refresh" type="button">refresh</button>
        </div>
        <div class="db-body" id="pr-list"></div>
      </div>`;

export function start() {
  const b = $('pr-refresh');
  if (b) b.onclick = () => load();
  load();
  if (P.timer === null) P.timer = setInterval(load, POLL_MS);
}

export function stop() {
  if (P.timer !== null) { clearInterval(P.timer); P.timer = null; }
  P.busy = false;
}

async function load() {
  if (P.busy) return;
  P.busy = true;
  try {
    P.doc = await getJSON('api/promises', { timeoutMs: 5000 });
    P.err = '';
  } catch (e) {
    P.err = (e && e.message) || String(e);
  } finally {
    P.busy = false;
  }
  render();
}

// Game seconds -> "14:00". 0 or less is no time.
export function clockOf(gts) {
  if (!(gts > 0)) return '';
  const s = Math.floor(gts) % 86400;
  return String(Math.floor(s / 3600)).padStart(2, '0') + ':' + String(Math.floor(s / 60) % 60).padStart(2, '0');
}

export function whoPromised(p) {
  const name = p.npcName || p.npcId || '?';
  if (p.by === 'npc') return name + ' promised V';
  if (p.by === 'v') return 'V promised ' + name;
  return 'V and ' + name + ' agreed';
}

// What the row is waiting on. A blocked one keeps its words; a nudged one says the time has come.
export function statusOf(p) {
  if (p.state === 'blocked') return { text: 'no time set' + (p.blocking ? ' (' + p.blocking.replace(/_/g, ' ') + ')' : ''), cls: 'warn' };
  const ends = clockOf(p.endsGts);
  if (p.fired === 'due') return { text: 'nudged' + (ends ? ' · ends ' + ends : ''), cls: 'ok' };
  const nudge = clockOf(p.nudgeGts);
  const rest = (nudge ? 'nudge at ' + nudge : 'waiting') + (ends ? ' · ends ' + ends : '');
  // A trip to the place (promise-travel.md): set off, or when they will.
  if (p.fired === 'leave') return { text: 'set off for ' + (p.placeName || p.place) + ' · ' + rest, cls: 'ok' };
  const leave = p.placeName ? clockOf(p.leaveGts) : '';
  return { text: (leave ? 'leaves at ' + leave + ' · ' : '') + rest, cls: '' };
}

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = String(text);
  return e;
}

function render() {
  const host = $('pr-list');
  if (!host) return;
  host.textContent = '';
  const d = P.doc;
  if (P.err) { set('pr-health', P.err, 'bad'); return; }
  if (!d || d.ok !== true) { set('pr-health', (d && d.note) || 'waiting for the game', 'warn'); return; }
  const rows = Array.isArray(d.promises) ? d.promises : [];
  set('pr-health', rows.length + ' open', 'ok');
  if (!rows.length) { host.append(el('div', 'pr-none', 'no open promises')); return; }
  const head = el('div', 'pr-row pr-head');
  for (const h of ['due', 'who', 'kind', 'what', 'status']) head.append(el('span', null, h));
  host.append(head);
  for (const p of rows) {
    const row = el('div', 'pr-row' + (p.state === 'blocked' ? ' pr-blocked' : ''));
    row.title = p.eventId + ' · said as "' + (p.time || '') + '"';
    const due = p.due || (p.time ? '"' + p.time + '"' : '—');
    const what = [p.action, p.place ? 'at ' + p.place : ''].filter(Boolean).join(' ');
    const st = statusOf(p);
    row.append(el('span', 'pr-due', due), el('span', 'pr-who', whoPromised(p)), el('span', 'pr-kind', p.kind),
               el('span', 'pr-what', what), el('span', 'pr-status' + (st.cls ? ' pr-' + st.cls : ''), st.text));
    host.append(row);
  }
}

export function renderForTests(doc, err = '') { P.doc = doc; P.err = err; render(); }
