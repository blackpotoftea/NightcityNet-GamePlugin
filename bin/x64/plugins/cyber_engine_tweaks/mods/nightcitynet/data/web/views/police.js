// police.js — our police: who owns crimes and why, the switch, the reports and what just happened.
//
// One read, /api/police (docs/design/police-dispatch.md §5). A pane of the AI tab, polled while shown:
// the stars, the reports and the events move as V plays. The switch is Settings → FEATURES (police.enabled).
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';

export const MARKUP = `
    <div class="card">
      <div class="card-head">
        <span>WHO OWNS CRIMES</span>
        <span class="right" id="pol-age"></span>
      </div>
      <div class="db-body" id="pol-owner"></div>
    </div>

    <div class="card">
      <div class="card-head">
        <span>THE FORCE</span>
        <span class="right" id="pol-force-n"></span>
        <button id="pol-pause" type="button">pause</button>
        <button id="pol-release" type="button">release all</button>
      </div>
      <div class="db-body" id="pol-force"></div>
    </div>

    <div class="card grow">
      <div class="card-head"><span>REPORTS</span><span class="right" id="pol-reports-n"></span></div>
      <div class="db-body" id="pol-reports"></div>
    </div>

    <div class="card">
      <div class="card-head"><span>WHAT HAPPENED</span><span class="right" id="pol-events-n"></span></div>
      <div class="db-body" id="pol-events"></div>
    </div>`;

const POLL_MS = 2000;
const P = { timer: null, busy: false, doc: null };

export function wire() {
  $('pol-pause').onclick = () => command({ op: $('pol-pause').dataset.paused === '1' ? 'resume' : 'pause' });
  $('pol-release').onclick = () => command({ op: 'release' });
}

function el(tag, text, cls) {
  const e = document.createElement(tag);
  if (text !== undefined && text !== null) e.textContent = String(text);
  if (cls) e.className = cls;
  return e;
}

function line(host, label, value, cls) {
  const row = el('div', null, 'pol-row');
  row.append(el('span', label + ': ', 'dim'), el('span', value, cls));
  host.append(row);
}

// Unread is said as unread, never as a clean 0 or "none".
function shown(v, unread = 'unread') {
  if (v === null || v === undefined) return unread;
  if (Array.isArray(v)) return v.length ? v.join(', ') : 'none';
  return String(v);
}

function renderOwner(d) {
  const host = $('pol-owner');
  host.textContent = '';
  const ours = d.owner === 'ours';
  line(host, 'owner', ours ? 'OURS' : 'vanilla', ours ? 'pol-ours' : 'pol-vanilla');
  line(host, 'why', d.why || '');
  line(host, 'our police', (d.takeover ? 'on' : 'off') + ' · the switch is Settings → FEATURES');
  line(host, 'stars', shown(d.heatStage));
  line(host, 'quest lock', shown(d.lockOwner));
  line(host, 'held off by', shown(d.offSources));
  if (d.unreadWhy) line(host, 'unread', d.unreadWhy, 'pol-warn');
  if (d.otherWraps && d.otherWraps.length) line(host, 'other mods on the door', d.otherWraps.join(', '), 'pol-warn');
  const calls = d.callsSeen || {};
  line(host, 'bystander calls', `${calls.calls || 0} (ours ${calls.ours || 0})`);
  // What officers search for now, and the police's file on each suspect (police-description.md §3).
  const lo = d.lookout;
  if (lo && lo.up) {
    const car = lo.vehicle && lo.vehicle.car ? ' · car ' + lo.vehicle.car : '';
    line(host, 'lookout', `report #${lo.report}: ${seenText(lo.seen)}${car}${lo.heatSeen ? '' : ' · heat not seen yet'}`,
      'pol-warn');
    const f = d.lookoutFit;
    line(host, 'V against it', f && f.fit
      ? `${f.fit} · agreed: ${(f.agreed || []).join(', ') || 'none'} · differed: ${(f.differed || []).join(', ') || 'none'}` +
        (f.steps ? ` · V's look read ${f.lookReads} times in ${f.steps} checks` : '')
      : 'no verdict', f && f.fit === 'unlike' ? '' : 'pol-warn');
  } else line(host, 'lookout', lo ? 'none up' : 'unread');
  const file = d.suspects && typeof d.suspects === 'object' ? d.suspects : null;
  if (!file) line(host, 'suspect file', 'unread');
  else if (!Object.keys(file).length) line(host, 'suspect file', 'nobody on file');
  for (const [who, rows] of Object.entries(file || {})) {
    const last = rows.length ? rows[rows.length - 1] : null;
    line(host, 'file: ' + who, `${rows.length} entr${rows.length === 1 ? 'y' : 'ies'}` +
      (last ? ` · newest #${last.report} as ${last.role}: ${seenText(last.seen)}` : ''));
  }
}

// {sex, worn} as the police hold it: "a man in a vest, pants, dressed in cheap street clothes (close)".
function seenText(s) {
  if (!s || typeof s !== 'object') return 'unread';
  const who = s.sex === 'F' ? 'a woman' : s.sex === 'M' ? 'a man' : 'someone';
  const w = s.worn || {};
  const bits = [w.wearing ? who + ' in ' + w.wearing : who];
  if (w.dress) bits.push(w.dress);
  if (w.chrome) bits.push(w.chrome);
  return bits.join(', ') + (w.seenAt ? ` (${w.seenAt})` : '');
}

function lookOf(w) {
  const l = w.look;
  if (!l || typeof l !== 'object') return 'heard, saw nothing';
  const bits = [];
  if (l.weapon && l.weapon.known) bits.push('weapon ' + (l.weapon.state || 'none'));
  if (l.aim && l.aim.known && l.aim.at) bits.push('aim ' + l.aim.at);
  if (l.ride && l.ride.known && l.ride.car) bits.push('car ' + l.ride.car);
  return bits.length ? bits.join(', ') : 'nothing readable';
}

// Pending says who is still to call and when; called says who and after how long; lapsed says why.
function callLine(r) {
  if (r.call === 'called') {
    const after = typeof r.calledAfterSec === 'number' ? ` after ${r.calledAfterSec.toFixed(1)} s` : '';
    return `called by ${r.callWhy || 'somebody'}${after}`;
  }
  if (r.call === 'lapsed') return 'nobody called — ' + (r.callWhy || 'no caller');
  const next = (r.callers || []).map((c) => `${c.npcId || c.eid}${c.victim ? ' (victim)' : ''} in ${c.inSec.toFixed(0)} s`);
  return 'call pending — ' + (next.length ? next.join(', ') : 'no caller left') + (r.callWhy ? ' · ' + r.callWhy : '');
}

// What the police wrote down when the call landed: where, the crime, the suspect and their car.
function recordLine(c) {
  const p = c.place || {};
  const where = [p.name, p.district].filter(Boolean).join(', ') || 'place unread';
  const bits = [`registered: ${where}`, `${c.crimeCount} crime(s), ${c.deaths} dead`];
  if (c.heard) bits.push('shots fired, no suspect');
  else if (c.suspect) {
    const s = c.suspect;
    const who = [s.sex === 'F' ? 'a woman' : s.sex === 'M' ? 'a man' : 'someone'];
    if (s.worn && s.worn.wearing) who.push('wearing ' + s.worn.wearing);
    if (s.weapon && s.weapon.known && s.weapon.state) who.push('weapon ' + s.weapon.state);
    bits.push(`suspect: ${who.join(', ')} (${c.suspectFrom})`);
  } else bits.push('no suspect: ' + (c.suspectFrom || 'unread'));
  for (const a of c.accomplices || []) {
    const who = a.sex === 'F' ? 'a woman' : a.sex === 'M' ? 'a man' : 'someone';
    bits.push('with ' + who + (a.worn && a.worn.wearing ? ' wearing ' + a.worn.wearing : ''));
  }
  if (c.vehicle && c.vehicle.car) bits.push('car: ' + c.vehicle.car);
  return bits.join(' · ');
}

// The force answering a report: its state and the units on it.
function responseLine(c) {
  const who = (c.units || []).length ? c.units.join(', ') : 'nobody yet';
  const level = c.level ? `level ${c.level}${c.levelWhy ? ' (' + c.levelWhy + ')' : ''} · ` : '';
  return `response: ${level}${c.state} · ${who}${c.why ? ' — ' + c.why : ''}`;
}

// One stop: how it stands, who talks, what V is charged with and what the charges allow, then what was done.
function appendStop(box, s) {
  const ended = s.state === 'holding' ? `since ${s.openedAt}` : `${s.openedAt}–${s.closedAt}`;
  const cls = s.state === 'holding' ? 'pol-warn' : s.state === 'opened fire' ? 'pol-vanilla' : 'pol-ours';
  box.append(el('div', `stop at ${s.tag} · ${s.state}${s.why ? ' — ' + s.why : ''} · ${ended}`, cls));
  const talker = s.officerName ? `${s.officerName} (${s.officer})` : s.officer;
  box.append(el('div', `suspect: ${s.suspect || 'unread'} · talking: ${talker} · ${s.beats} beat(s)`, 'pol-record'));
  box.append(el('div', `charges: ${s.charges || 'none'} → ${s.outcome || 'unread'}`, 'pol-record'));
  for (const a of s.acts || []) box.append(el('div', `${a.at}  ${a.text}`, 'pol-witness'));
}

function renderReports(reports, stops, calls) {
  const host = $('pol-reports');
  host.textContent = '';
  $('pol-reports-n').textContent = String(reports.length);
  const ids = new Set(reports.map((r) => r.id));
  // A cordon raised by hand stops V for no report; its stops are shown on their own.
  for (const s of [...stops].reverse().filter((x) => !ids.has(x.report))) {
    const box = el('div', null, 'pol-report');
    box.append(el('div', s.report ? `report #${s.report} no longer kept` : 'no report', 'pol-report-head'));
    appendStop(box, s);
    host.append(box);
  }
  if (!reports.length) { host.append(el('div', 'no reports in this world', 'dim')); return; }
  for (const r of [...reports].reverse()) {
    const box = el('div', null, 'pol-report');
    let head;
    if (r.from === 'call') {
      head = `#${r.id} call from ${(r.caller && r.caller.npcId) || 'an unread caller'}`;
    } else {
      const by = r.perceivers ? ` by ${r.perceivers}` : '';
      head = `#${r.id} ${r.perceived || 'seen'}${by} · ${r.crimeCount} crime(s), ${r.deaths || 0} dead · ` +
             (r.crimes || []).join(', ');
    }
    box.append(el('div', head, 'pol-report-head'));
    if (r.from === 'crime' && r.call) box.append(el('div', callLine(r), r.call === 'called' ? 'pol-ours' : 'pol-warn'));
    if (r.jurisdiction && r.jurisdiction.who === 'corporate') {
      box.append(el('div', `case for ${r.jurisdiction.name || 'a corp'} — their security, not the NCPD`, 'pol-warn'));
    } else if (r.jurisdiction && r.jurisdiction.who === 'gang') {
      box.append(el('div', `a matter for ${r.jurisdiction.name || 'a gang'} — they settle it, not the NCPD`, 'pol-warn'));
    }
    if (r.record) box.append(el('div', recordLine(r.record), 'pol-record'));
    if (r.witnessWhy) box.append(el('div', 'no witness scan: ' + r.witnessWhy, 'pol-warn'));
    for (const w of r.witnesses || []) {
      const d = typeof w.dist === 'number' ? w.dist.toFixed(1) + ' m' : '?';
      box.append(el('div', `${w.npcId || w.eid} · ${d} · ${lookOf(w)}`, 'pol-witness'));
    }
    if (r.from === 'call') box.append(el('div', lookOf({ look: r.look }), 'pol-witness'));
    for (const c of calls.filter((x) => x.report === r.id)) box.append(el('div', responseLine(c), 'pol-record'));
    for (const s of stops.filter((x) => x.report === r.id)) appendStop(box, s);
    host.append(box);
  }
}

function renderEvents(events) {
  const host = $('pol-events');
  host.textContent = '';
  $('pol-events-n').textContent = String(events.length);
  if (!events.length) { host.append(el('div', 'nothing yet in this world', 'dim')); return; }
  for (const e of [...events].reverse()) {
    const row = el('div', null, 'pol-row');
    row.append(el('span', e.at + '  ', 'dim'), el('span', e.text));
    host.append(row);
  }
}

// `force` (/api/police/force) puts each report's response on its card; absent, the cards go without it.
function render(d, force) {
  P.doc = d;
  renderOwner(d);
  const calls = force && Array.isArray(force.calls) ? force.calls : [];
  renderReports(Array.isArray(d.reports) ? d.reports : [], Array.isArray(d.stops) ? d.stops : [], calls);
  renderEvents(Array.isArray(d.events) ? d.events : []);
}

export const renderForTests = render;

// V's heat and the districts', hottest first (police-dispatch.md §3.4a).
function heatText(h) {
  if (!h) return 'unread';
  const areas = Object.entries(h.areas || {}).sort((a, b) => b[1] - a[1]);
  return [`V ${h.v}`, ...areas.map(([d, n]) => `${d} ${n}`)].join(' · ');
}

// The standing force (police-force.md §3.5, §3.4b): the shift it is on, the calls being answered, the switch.
function renderForce(f) {
  const host = $('pol-force');
  host.textContent = '';
  if (!f || !f.loaded) {
    $('pol-force-n').textContent = '';
    host.append(el('div', 'no force in this world', 'dim'));
    return;
  }
  const units = Array.isArray(f.units) ? f.units : [];
  const by = {};
  for (const u of units) by[u.state] = (by[u.state] || 0) + 1;
  $('pol-force-n').textContent = `${units.length} units`;
  $('pol-pause').textContent = f.paused ? 'resume' : 'pause';
  $('pol-pause').dataset.paused = f.paused ? '1' : '0';
  line(host, 'hour', f.hour >= 0 ? String(f.hour) : 'unread');
  line(host, 'weather', f.weather || 'unread');
  line(host, 'units', Object.keys(by).map((k) => `${by[k]} ${k}`).join(', ') || 'none');
  line(host, 'heat', heatText(f.heat));
  if (f.paused) line(host, 'paused', 'no new legs are planned', 'warn');
  const calls = Array.isArray(f.calls) ? f.calls : [];
  if (!calls.length) { host.append(el('div', 'no call answered in this world', 'dim')); return; }
  for (const c of [...calls].reverse()) {
    const row = el('div', null, 'pol-row');
    const who = (c.units || []).length ? (c.units || []).join(', ') : 'nobody yet';
    row.append(el('span', `#${c.report} ${c.state}  `, 'dim'), el('span', `${who}${c.why ? ' — ' + c.why : ''}`));
    host.append(row);
  }
}

export const renderForceForTests = renderForce;

async function load() {
  if (P.busy) return;
  P.busy = true;
  try {
    const d = await getJSON('api/police', { timeoutMs: 4000 });
    let force = null;
    try { force = await getJSON('api/police/force', { timeoutMs: 4000 }); }
    catch (e) { $('pol-force-n').textContent = 'the force did not answer: ' + ((e && e.message) || e); }
    render(d, force);
    $('pol-age').textContent = '';
    if (force) renderForce(force);
  } catch (e) {
    $('pol-age').textContent = 'cannot reach the mod: ' + ((e && e.message) || e);
  } finally {
    P.busy = false;
  }
}

async function command(body) {
  try {
    const r = await postJSON('api/police/force/command', body);
    if (!r.ok) $('pol-age').textContent = 'command refused: ' + (r.why || r.error || 'unknown');
  } catch (e) {
    $('pol-age').textContent = 'command refused: ' + ((e && e.message) || e);
  }
  load();
}

export function startPoll() {
  load();
  if (P.timer === null) P.timer = setInterval(load, POLL_MS);
}

// `busy` is left to the read in flight: clearing it here let a quick return start a second one beside it.
export function stopPoll() {
  if (P.timer !== null) { clearInterval(P.timer); P.timer = null; }
}
