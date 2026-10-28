// dom.js — the four helpers every view needs. Kept apart from the views so that adding one is not
// an edit to a 900-line file, and so `set()`'s "textContent, never innerHTML" rule lives in one
// place rather than being re-decided per caller.
'use strict';

export const $ = (id) => document.getElementById(id);

// An identical textContent still replaces the text node, which collapses any selection in it.
const STATES = ['ok', 'bad', 'warn'];
export function set(id, text, cls) {
  const el = $(id); if (!el) return;
  const t = String(text);
  // Exactly the wanted state: an element carrying two would otherwise match and keep the stale one.
  const states = STATES.filter((s) => el.classList.contains(s));
  const classSame = cls ? (states.length === 1 && states[0] === cls) : states.length === 0;
  if (el.textContent === t && classSame) return;
  el.textContent = t;
  el.classList.remove(...STATES);
  if (cls) el.classList.add(cls);
}

export function fmtMs(ms) {
  if (ms == null || ms < 0) return '—';
  if (ms < 1000) return ms + ' ms';
  const s = Math.floor(ms / 1000);
  if (s < 60) return s + ' s';
  const m = Math.floor(s / 60);
  if (m < 60) return m + ':' + String(s % 60).padStart(2, '0');
  return Math.floor(m / 60) + ' h ' + (m % 60) + ' m';
}

export function h3(text) { const h = document.createElement('h3'); h.textContent = text; return h; }

// One "label value" pair of a .meta row. Returns the span so a caller can update it in place.
export function kv(host, k, v) {
  const s = document.createElement('span');
  const b = document.createElement('b'); b.textContent = k + ' ';
  s.append(b, document.createTextNode(String(v)));
  host.append(s);
  return s;
}

export const svgEl = (n, attrs) => {
  const e = document.createElementNS('http://www.w3.org/2000/svg', n);
  for (const k in attrs) e.setAttribute(k, attrs[k]);
  return e;
};
