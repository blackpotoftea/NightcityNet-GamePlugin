// weather.js — WORLD STATE > Weather: now, today hour by hour, and the month as a calendar, with the
// severe spells and events ahead. /api/weather is posted by the game thread while this polls
// (Board.h); the panel never reaches the model. docs/design/weather-native-api.md §6b.
//
// The forecast is exact (§6a): the model is deterministic, so what the calendar shows is what will come.
'use strict';

import { $, set } from '../core/dom.js';
import { getJSON } from '../core/api.js';

const POLL_MS = 2000;
const KINDS = ['sunny', 'cloudy', 'rain', 'storm', 'sandstorm', 'acid_rain', 'fog'];
const SEVERE = new Set(['storm', 'sandstorm', 'acid_rain']);
const ICON = { sunny: '☀', cloudy: '☁', rain: '🌧', storm: '⛈', sandstorm: '🌪', acid_rain: '☣', fog: '🌫' };
const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September',
                'October', 'November', 'December'];

const X = { timer: null, busy: false, doc: null, err: '' };

export const MARKUP = `
      <div class="card ws-bar">
        <div class="card-head">
          <span>WEATHER</span>
          <span class="right" id="wx-health"></span>
        </div>
      </div>
      <div class="card wx-hero" id="wx-now"></div>
      <div class="card ws-bar">
        <div class="card-head"><span>TODAY</span><span class="right" id="wx-today-sub"></span></div>
        <div class="db-body" id="wx-today"></div>
      </div>
      <div class="wx-split">
        <div class="card grow">
          <div class="card-head"><span>MONTH</span><span class="right" id="wx-span"></span></div>
          <div class="db-body" id="wx-days"></div>
        </div>
        <div class="card side">
          <div class="card-head"><span>SEVERE</span><span class="right" id="wx-severe-n"></span></div>
          <div class="db-body" id="wx-severe"></div>
          <div class="card-head"><span>EVENTS</span><span class="right" id="wx-events-n"></span></div>
          <div class="db-body" id="wx-events"></div>
        </div>
      </div>`;

export function start() {
  load();
  if (X.timer === null) X.timer = setInterval(load, POLL_MS);
}

// Leaving the pane stops the forecast being built: asking is the only subscription.
export function stop() {
  if (X.timer !== null) { clearInterval(X.timer); X.timer = null; }
  X.busy = false;
}

async function load() {
  if (X.busy) return;
  X.busy = true;
  try {
    X.doc = await getJSON('api/weather', { timeoutMs: 5000 });
    X.err = '';
  } catch (e) {
    X.err = (e && e.message) || String(e);
  } finally {
    X.busy = false;
  }
  render();
}

// "18:00 · 2077-05-03" -- an hour index read against the forecast's own days.
export function hourLabel(h, days) {
  const day = Math.floor(h / 24);
  const d = (days || []).find((x) => x.day === day);
  const hh = String(((h % 24) + 24) % 24).padStart(2, '0') + ':00';
  return hh + ' · ' + (d && d.date ? d.date : 'day ' + day);
}

export function whenLabel(s) {
  if (s.already) return 'now';
  return 'in ' + (s.inHours >= 48 ? Math.round(s.inHours / 24) + ' d' : s.inHours + ' h');
}

export function lastsLabel(s) {
  const n = s.hours + (s.pastEnd ? '+' : '');
  return s.hours >= 48 ? Math.round(s.hours / 24) + (s.pastEnd ? '+' : '') + ' d' : n + ' h';
}

const label = (k) => String(k || '?').replace('_', ' ');
const num = (v, d = 1) => (typeof v === 'number' ? v.toFixed(d) : '—');
const deg = (v) => (typeof v === 'number' ? Math.round(v) + '°' : '—');

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = String(text);
  return e;
}

// "2077-06-12" -> {y, m (1-12), d, wd (0 = Monday)}; null for anything else.
export function parseIso(iso) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso || ''));
  if (!m) return null;
  const y = +m[1], mo = +m[2], d = +m[3];
  const wd = (new Date(Date.UTC(y, mo - 1, d)).getUTCDay() + 6) % 7;
  return { y, m: mo, d, wd };
}
const daysIn = (y, m) => new Date(Date.UTC(y, m, 0)).getUTCDate();
const isoOf = (y, m, d) => `${y}-${String(m).padStart(2, '0')}-${String(d).padStart(2, '0')}`;

// The game posts every 2 s while this polls; older than this, the copy is not the world any more.
const STALE_MS = 10000;

// Nothing on screen that the game did not just say: an unknown, unreachable or stale answer clears
// the panes, or the last session's weather stays up looking current (seen 2026-10-03 at the main menu).
function blank() {
  for (const id of ['wx-now', 'wx-today', 'wx-severe', 'wx-events', 'wx-days']) { const e = $(id); if (e) e.textContent = ''; }
  for (const id of ['wx-severe-n', 'wx-events-n', 'wx-span', 'wx-today-sub']) set(id, '');
}

function render() {
  const d = X.doc;
  if (X.err) { blank(); set('wx-health', X.err, 'bad'); return; }
  if (!d || d.ok !== true) { blank(); set('wx-health', (d && d.why) || 'waiting for the game', 'warn'); return; }
  if ((d.ageMs || 0) > STALE_MS) {
    blank();
    set('wx-health', 'no weather from the game for ' + Math.round(d.ageMs / 1000) + ' s (menu or loading?)', 'warn');
    return;
  }
  set('wx-health', 'updated ' + Math.round((d.ageMs || 0) / 1000) + ' s ago', 'ok');
  const f = d.forecast || {};
  renderNow(d.now || {});
  renderToday(f);
  renderMonth(f);
  renderSpells('wx-severe', 'wx-severe-n', f.known ? f.severe : null, f.days, 'nothing severe this month');
  renderSpells('wx-events', 'wx-events-n', f.known ? f.events : null, f.days, 'no event ahead');
}

function renderNow(n) {
  const host = $('wx-now');
  host.textContent = '';
  if (n.known !== true) {
    host.append(el('div', 'wx-unknown', 'unknown: ' + (n.why || 'no answer')));
    if (n.engine) host.append(el('div', 'wx-meta', 'the game shows: ' + label(n.engine)));
    return;
  }
  const a = n.air || {}, o = n.outlook || {};
  if (SEVERE.has(n.kind) || o.event) {
    const alert = el('div', 'wx-alert' + (SEVERE.has(n.kind) ? ' wx-alert-severe' : ''));
    alert.append(el('b', null, SEVERE.has(n.kind) ? 'Severe weather: ' + label(n.kind) : label(o.event)));
    if (o.event) alert.append(el('span', null, `  ${label(o.event)} · day ${o.eventDay} · ${o.eventHoursLeft} h left`));
    host.append(alert);
  }
  const main = el('div', 'wx-hero-main');
  const glyph = el('div', 'wx-glyph wx-bg-' + n.kind, ICON[n.kind] || '?');
  const big = el('div', 'wx-hero-temp');
  big.append(el('div', 'wx-temp-big', deg(a.tempC)), el('div', 'wx-kind wx-k-' + n.kind, label(n.kind)));
  const facts = el('div', 'wx-facts');
  const fact = (k, v) => { const f = el('div', 'wx-fact'); f.append(el('span', 'wx-fact-k', k), el('span', 'wx-fact-v', v)); facts.append(f); };
  fact('humidity', num((a.humidity || 0) * 100, 0) + ' %');
  fact('wind', num(a.wind) + ' m/s');
  fact('rain', num(a.rainMmH) + ' mm/h');
  fact('visibility', num(a.visibilityKm) + ' km');
  fact('pressure', num(a.pressureHpa, 0) + ' hPa');
  if (o.watch) fact('watch', label(o.watch) + ' brewing');
  main.append(glyph, big, facts);
  host.append(main);
  const sky = n.sky || {};
  const skyText = sky.on === false ? 'sky drive off'
    : sky.held ? 'sky held: ' + sky.held
    : sky.written ? 'sky set to ' + sky.written : 'sky: following';
  const rain = typeof n.rainIntensity === 'number' && n.rainIntensity >= 0 ? n.rainIntensity.toFixed(2) : '?';
  host.append(el('div', 'wx-meta wx-dim',
    `${n.version} · seed ${n.seed} · game hour ${n.hour} · game shows ${n.engineRaw || label(n.engine)} · ${skyText} · rain falling ${rain}`));
}

// The next 24 hours: a column an hour, tinted by its weather, with the temperature drawn across.
function renderToday(f) {
  const host = $('wx-today');
  host.textContent = '';
  const hours = f.known === true && Array.isArray(f.next24) ? f.next24 : [];
  set('wx-today-sub', hours.length ? 'next ' + hours.length + ' hours' : '');
  if (!hours.length) return;
  const wrap = el('div', 'wx-hours');
  const temps = hours.map((h) => Number(h[1]) || 0);
  const lo = Math.min(...temps), hi = Math.max(...temps), span = Math.max(hi - lo, 1);
  hours.forEach((h, i) => {
    const hod = ((f.fromHour || 0) + 1 + i) % 24;
    const col = el('div', 'wx-hour wx-bg-' + h[0]);
    col.title = `${String(hod).padStart(2, '0')}:00 · ${label(h[0])} · ${num(h[1])} °C`;
    col.append(el('span', 'wx-hour-t', deg(h[1])), el('span', 'wx-hour-i', ICON[h[0]] || '?'),
               el('span', 'wx-hour-h', String(hod).padStart(2, '0')));
    wrap.append(col);
  });
  // The curve, in a 0..100 box stretched over the columns: x at each column's middle.
  const svgNs = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(svgNs, 'svg');
  svg.setAttribute('class', 'wx-curve');
  svg.setAttribute('viewBox', '0 0 100 100');
  svg.setAttribute('preserveAspectRatio', 'none');
  const pts = temps.map((t, i) => `${((i + 0.5) / temps.length * 100).toFixed(2)},${(78 - (t - lo) / span * 46).toFixed(2)}`);
  const line = document.createElementNS(svgNs, 'polyline');
  line.setAttribute('points', pts.join(' '));
  line.setAttribute('class', 'wx-curve-line');
  svg.append(line);
  wrap.append(svg);
  host.append(wrap);
}

// The month as a calendar: the current civil month from the 1st, past days dim, today ringed, then
// any later month the forecast reaches. A day the forecast does not cover has no weather drawn.
function renderMonth(f) {
  const host = $('wx-days');
  host.textContent = '';
  if (f.known !== true) { set('wx-span', ''); host.append(el('div', 'wx-dim', f.why || 'no forecast')); return; }
  const byIso = new Map();
  for (const d of f.days || []) if (d.date) byIso.set(d.date, d);
  const first = (f.days || []).find((d) => d.date);
  let today = first && parseIso(first.date);
  // Forecast hours start at the NEXT hour; at 23:xx that is tomorrow, and today is the day before.
  if (today && typeof f.fromHour === 'number' && first.day > Math.floor(f.fromHour / 24)) {
    const t = new Date(Date.UTC(today.y, today.m - 1, today.d - 1));
    today = parseIso(isoOf(t.getUTCFullYear(), t.getUTCMonth() + 1, t.getUTCDate()));
  }
  if (!today) { set('wx-span', ''); host.append(el('div', 'wx-dim', 'the forecast has no dates')); return; }
  const lastIso = [...byIso.keys()].sort().pop();
  const last = parseIso(lastIso);
  set('wx-span', `${byIso.size} days forecast`);
  let y = today.y, m = today.m;
  for (let guard = 0; guard < 3; guard++) {
    host.append(monthBlock(y, m, today, byIso));
    if (y > last.y || (y === last.y && m >= last.m)) break;
    m += 1;
    if (m > 12) { m = 1; y += 1; }
  }
}

function monthBlock(y, m, today, byIso) {
  const block = el('div', 'wx-month');
  block.append(el('div', 'wx-month-title', `${MONTHS[m - 1]} ${y}`));
  const grid = el('div', 'wx-cal');
  for (const w of WEEKDAYS) grid.append(el('div', 'wx-cal-wd', w));
  const lead = parseIso(isoOf(y, m, 1)).wd;
  for (let i = 0; i < lead; i++) grid.append(el('div', 'wx-cal-cell wx-cal-empty'));
  for (let d = 1; d <= daysIn(y, m); d++) {
    const iso = isoOf(y, m, d);
    const fd = byIso.get(iso);
    const isToday = y === today.y && m === today.m && d === today.d;
    const isPast = !fd && (y < today.y || (y === today.y && (m < today.m || (m === today.m && d < today.d))));
    const cell = el('div', 'wx-cal-cell' + (isToday ? ' wx-cal-today' : '') + (isPast ? ' wx-cal-past' : '')
                     + (fd ? ' wx-bg-' + fd.main : ''));
    cell.append(el('span', 'wx-cal-d', String(d)));
    if (fd) {
      const severe = KINDS.some((k) => SEVERE.has(k) && (fd.hoursOf || {})[k]);
      cell.title = `${iso} · ${label(fd.main)} · ${num(fd.tempMin, 0)}..${num(fd.tempMax, 0)} °C`
                 + (severe ? ' · severe weather' : '');
      cell.append(el('span', 'wx-cal-i', ICON[fd.main] || '?'));
      cell.append(el('span', 'wx-cal-t', `${deg(fd.tempMax)} / ${deg(fd.tempMin)}`));
      if (severe) cell.append(el('span', 'wx-cal-sev', '●'));
      const bar = el('span', 'wx-bar');
      for (const k of KINDS) {
        const n = (fd.hoursOf || {})[k];
        if (!n) continue;
        const seg = el('span', 'wx-seg wx-k-' + k);
        seg.style.flex = String(n);
        seg.title = `${label(k)} ${n} h`;
        bar.append(seg);
      }
      cell.append(bar);
    }
    grid.append(cell);
  }
  block.append(grid);
  return block;
}

function renderSpells(hostId, countId, list, days, none) {
  const host = $(hostId);
  host.textContent = '';
  if (!Array.isArray(list)) { set(countId, ''); return; }
  set(countId, String(list.length));
  if (list.length === 0) { host.append(el('div', 'wx-dim', none)); return; }
  for (const s of list) {
    const row = el('div', 'wx-spell' + (s.already ? ' wx-live' : ''));
    row.append(el('span', 'wx-spell-i', ICON[s.kind] || '•'),
               el('span', 'wx-kind wx-k-' + s.kind, label(s.kind)),
               el('span', 'wx-when', whenLabel(s)),
               el('span', 'wx-dim', 'for ' + lastsLabel(s) + ' · from ' + hourLabel(s.startHour, days)));
    host.append(row);
  }
}

export function renderForTests(doc) { X.doc = doc; X.err = ''; render(); }
