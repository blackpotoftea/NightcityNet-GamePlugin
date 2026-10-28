// ai.js — AI: what the model is told it can do.
//
// A GROUP, not a tab. Actions is the first pane; the next is a PANES row plus an
// <div id="ai-pane-KEY">, and test_ai_actions.mjs holds those two halves against each other.
//
// The verb table is compiled into the DLL, so this renders `AllVerbs()` straight out -- there is no
// file left to open (docs/design/action-catalog.md). Two states are marked because both are silent
// in play: a verb NOTHING OFFERS (the model can never write it), and a sheet verb that RESOLVES TO
// NOTHING (offered and it can never work -- `Move To Location`'s old state, on 158 sheets at once).
'use strict';

import { $ } from '../core/dom.js';
import { getJSON } from '../core/api.js';
import * as Reactions from './reactions.js';
import * as Promises from './promises.js';
import * as Police from './police.js';

// Adding a pane is a row here plus a <div id="ai-pane-KEY"> in MARKUP. Exported so the test can
// hold the two halves together -- a row with no div is a button that reveals nothing.
export const PANES = [
  { key: 'actions', label: 'Actions' },
  { key: 'decisions', label: 'Decisions' },
  { key: 'reactions', label: 'Reactions' },
  { key: 'promises', label: 'Promises' },
  { key: 'police', label: 'Police' },
];

export const MARKUP = `
    <div class="ws-strip" id="ai-strip"></div>

    <div class="ws-pane" id="ai-pane-actions">
      <div class="card ws-bar">
        <div class="card-head">
          <span>VERB TABLE</span>
          <span class="right" id="ai-health"></span>
          <button id="ai-refresh" type="button">refresh</button>
        </div>
        <div class="db-body">
          <div class="q-counts" id="ai-counts"></div>
          <div class="q-controls">
            <label>show
              <select id="ai-filter">
                <option value="">every verb</option>
                <option value="offered">offered to the model</option>
                <option value="unoffered">nothing offers it</option>
                <option value="bodiless">works with no body</option>
                <option value="tail">takes an argument</option>
              </select>
            </label>
            <label>kind
              <select id="ai-group"><option value="">all kinds</option></select>
            </label>
            <input id="ai-search" type="text" placeholder="id, offered name or spelling">
            <span class="q-note" id="ai-note"></span>
          </div>
        </div>
      </div>

      <div class="card grow ai-table-card">
        <div class="card-head">
          <span>ACTIONS</span>
          <span class="ai-hint">click a row for when it is offered, and what the prompt says about it</span>
          <span class="right" id="ai-shown"></span>
        </div>
        <div class="db-body ai-scroll">
          <table class="ai-verbs">
            <thead>
              <tr>
                <th>id</th>
                <th>the model writes</th>
                <th>needs a body</th>
                <th>carries an argument</th>
                <th>also accepted from the model</th>
              </tr>
            </thead>
            <tbody id="ai-rows"></tbody>
          </table>
        </div>
      </div>
    </div>

    <div class="ws-pane" id="ai-pane-decisions" hidden>
      <div class="card ws-bar">
        <div class="card-head">
          <span>TYPED DECISIONS</span>
          <span class="right" id="ai-dec-note"></span>
          <button id="ai-dec-refresh" type="button">refresh</button>
        </div>
        <div class="db-body">
          <table class="tbl">
            <thead>
              <tr>
                <th>npc</th>
                <th>it chose</th>
                <th>margin</th>
                <th>the reply wrote</th>
                <th>outcome</th>
                <th>ms</th>
              </tr>
            </thead>
            <tbody id="ai-dec-rows"></tbody>
          </table>
        </div>
      </div>
    </div>

    <div class="ws-pane" id="ai-pane-reactions" hidden>${Reactions.MARKUP}</div>

    <!-- PROMISES: every open promise V has with anyone. Its own view (promises.js); this is the host. -->
    <div class="ws-pane" id="ai-pane-promises" hidden>${Promises.MARKUP}</div>

    <!-- POLICE: who owns crimes, the force, the reports. Its own view (police.js); this is the host. -->
    <div class="ws-pane" id="ai-pane-police" hidden>${Police.MARKUP}</div>
`;

// The catalog as the DLL serves it. It does not change while the game runs -- the table is compiled --
// so it is fetched on open, never polled.
const A = { verbs: [], groups: [], q: '', filter: '', group: '', err: '', open: '', tpl: null,
            pane: 'actions' };

// What a section is FOR, in the words of somebody reading the panel rather than the enum.
const GROUP_NOTE = {
  conversation: 'the bookends — every reply ends with one of these',
  movement:     'where their body goes',
  combat:       'a gun out, and a fight started',
  body:         'what they do with themselves: clothes, a chair, a cigarette',
  goods:        'things and eddies changing hands',
  phone:        'what reaches somebody who is not standing here',
};

// WHEN IS THIS VERB OFFERED, as a sentence. The condition is a predicate tree (world-predicates.md);
// this names each leaf in the words a reader of the panel has, and nothing else in the mod reads
// these strings -- they are a rendering, never a second vocabulary the engine consults.
const LEAF = {
  materialised: (v) => (v === false ? 'they are NOT standing here' : 'they are standing here'),
  party:        (v) => (v === false ? 'they are not walking with V' : 'they are walking with V'),
  sells:        (v) => (v === false ? 'they have nothing to sell' : 'they have something to sell'),
  car_here:     (v) => (v === false ? 'there is no car here' : 'there is a car here to get into'),
  in_combat:    (v) => (v === false ? 'they are not fighting' : 'they are fighting'),
  undressed:    (v) => (v === false ? 'they are dressed' : (v === true ? 'they are undressed' : `they are ${v}`)),
  state:        (v) => `they are ${v === 'Driving' ? 'in a vehicle' : (v === 'Synced' ? 'mid-scene with somebody' : v)}`,
  can:          (v) => `the state gate allows ${v}`,
};

// One line per clause. A top-level `all` flattens, because every line has to hold for the verb to be
// offered and that reads as a list.
//
// NEGATION DOES NOT DISTRIBUTE. `not{all:[A,B]}` is "A and B are not BOTH true", not "neither is" --
// flattening it into two NOT lines states something stricter than the condition, which is the one
// mistake a pane like this must not make. Anything under a `not` that is not a single leaf is
// rendered as one clause with its own shape spelled out instead.
export function clauses(cond, out = [], negate = false) {
  if (!cond || typeof cond !== 'object') return out;
  if (Object.keys(cond).length === 0) return out;

  if (cond.all && !negate) { for (const c of cond.all) clauses(c, out, false); return out; }
  if (cond.not) {
    const inner = cond.not;
    const nested = inner && typeof inner === 'object' && (inner.all || inner.any || inner.not);
    if (!nested) return clauses(inner, out, !negate);
    out.push({ text: phrase(inner), no: true });
    return out;
  }
  out.push({ text: phrase(cond), no: negate });
  return out;
}

// One condition as one readable phrase, whatever its shape.
function phrase(cond) {
  if (!cond || typeof cond !== 'object') return String(cond);
  if (cond.all) return cond.all.map(phrase).join(' AND ');
  if (cond.any) return '(' + cond.any.map(phrase).join(' OR ') + ')';
  if (cond.not) return 'NOT ' + phrase(cond.not);
  const keys = Object.keys(cond);
  const leaf = keys.find((k) => k !== 'of' && k !== 'op' && k !== 'value' && k !== 'phase');
  const say  = LEAF[leaf];
  if (say) return say(cond[leaf]);
  return `${leaf}: ${JSON.stringify(cond[leaf])}`;
}

export function wire() {
  buildStrip();
  // buildStrip only lights a button. Without this, the day a second pane is added both render
  // stacked until somebody clicks the strip -- invisible with one pane.
  setPane(PANES[0].key);
  $('ai-refresh').onclick  = () => load();
  $('ai-filter').onchange  = () => { A.filter = $('ai-filter').value; renderRows(); };
  $('ai-group').onchange   = () => { A.group = $('ai-group').value; renderRows(); };
  // The table is already local, so filter on every keystroke; Enter would just be a rule to remember.
  $('ai-search').oninput   = () => { A.q = $('ai-search').value.trim().toLowerCase(); renderRows(); };
  $('ai-dec-refresh').onclick = () => loadDecisions();
  Reactions.wire();
  Police.wire();
}

// ---------------------------------------------------------------------------------------------
// decisions -- the live window on the typed fast path
// ---------------------------------------------------------------------------------------------

// A ring in the DLL, newest first. Fetched on demand rather than polled: it only moves when a turn
// runs, and a panel that polls an idle game is a panel nobody leaves open.
// TOLD BY THE STREAM. app.js hands this every `decision` event; it prepends one row rather than
// refetching, so an open pane moves as the turn happens and a closed one costs nothing.
export function onDecision(ev) {
  const body = $('ai-dec-rows');
  if (!body) return;            // the pane has never been opened: the ring has it when it is
  body.prepend(decisionRow(ev));
  while (body.children.length > 60) body.lastChild.remove();
  const note = $('ai-dec-note');
  if (note) note.textContent = `live -- newest first`;
}

function decisionRow(r) {
  const tr = document.createElement('tr');
  const cell = (text, cls) => {
    const td = document.createElement('td');
    td.textContent = text;
    if (cls) td.className = cls;
    tr.append(td);
    return td;
  };
  cell(r.npc || r.npcId || '?');
  cell(r.error ? '--' : (r.choice || '--'));
  cell(r.margin == null ? '' : Number(r.margin).toFixed(2));
  // THE FREE A/B: what the reply tagged, beside what the decision picked. A disagreement is the
  // only row worth reading, so it is marked rather than left to be spotted.
  const tag = cell(r.tag || '--');
  if (r.tag && r.choice && r.tag !== r.choice) tag.className = 'ai-bad';
  cell(r.error ? r.error : (r.outcome || ''), r.outcome === 'accept' ? 'ai-ok' : '');
  cell(r.ms == null ? '' : String(r.ms));
  return tr;
}

export async function loadDecisions() {
  const note = $('ai-dec-note');
  const body = $('ai-dec-rows');
  if (!note || !body) return;
  body.replaceChildren();
  let rows = [];
  try {
    const j = await getJSON('api/decisions');
    rows = Array.isArray(j.rows) ? j.rows : [];
  } catch (e) {
    note.textContent = 'unreachable';
    return;
  }
  if (rows.length === 0) {
    // NOT AN ERROR, and the commonest state: the switch is off, or no turn has offered a verb.
    note.textContent = 'nothing yet -- off, or no turn has had an action to decide';
    return;
  }
  const took = rows.filter((r) => r.outcome === 'accept').length;
  const moved = rows.filter((r) => r.outcome === 'accept' && r.choice !== r.tag).length;
  note.textContent = `${rows.length} kept - ${took} accepted, ${moved} changed the tag`;

  for (const r of rows) body.append(decisionRow(r));
}

function buildStrip() {
  const host = $('ai-strip');
  host.textContent = '';
  for (const p of PANES) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'ws-pane-btn' + (p.key === PANES[0].key ? ' active' : '');
    b.dataset.pane = p.key;
    b.textContent = p.label;
    b.onclick = () => setPane(p.key);
    host.append(b);
  }
}

function setPane(key) {
  for (const b of document.querySelectorAll('#ai-strip .ws-pane-btn')) {
    b.classList.toggle('active', b.dataset.pane === key);
  }
  for (const p of PANES) {
    const host = $('ai-pane-' + p.key);
    if (host) host.hidden = (p.key !== key);
  }
  // Fetched when opened, not with the tab: the table only moves when this pane edits it.
  if (key === 'reactions') Reactions.load();
  // The polled panes: only while shown, and app.js stops them when the tab is left.
  A.pane = key;
  if (key === 'promises') Promises.start(); else Promises.stop();
  if (key === 'police') Police.startPoll(); else Police.stopPoll();
}

export function stopPoll() { Promises.stop(); Police.stopPoll(); }
export function resumePoll() {
  if (A.pane === 'promises') Promises.start();
  if (A.pane === 'police') Police.startPoll();
}

// ---------------------------------------------------------------------------------------------
// loading
// ---------------------------------------------------------------------------------------------

export async function load() {
  A.err = '';
  try {
    const j = await getJSON('api/actions/catalog');
    A.verbs = Array.isArray(j.verbs) ? j.verbs : [];
    // THE SERVER'S ORDER, not one derived from the rows: a list built from what the verbs happen to
    // mention would reshuffle the sections every time the table changed.
    A.groups = Array.isArray(j.groups) ? j.groups : [];
  } catch (e) {
    A.verbs = [];
    A.groups = [];
    A.err = String((e && e.message) || e);
  }
  // The prompt half, read once: a row's detail quotes the verb's own file rather than paraphrasing it.
  // Null stays null on failure so the detail says "could not read" instead of "no paragraph".
  A.tpl = await readActions();
  renderCounts();
  renderGroupFilter();
  renderRows();
}

// The kind picker, built from the server's list so a group added to the table appears here without
// a second edit -- the drift that a hand-kept copy guarantees.
function renderGroupFilter() {
  const sel = $('ai-group');
  const keep = sel.value;
  sel.textContent = '';
  const all = document.createElement('option');
  all.value = ''; all.textContent = 'all kinds';
  sel.append(all);
  for (const g of A.groups) {
    const o = document.createElement('option');
    o.value = g; o.textContent = g;
    sel.append(o);
  }
  sel.value = A.groups.includes(keep) ? keep : '';
  A.group = sel.value;
}

// ---------------------------------------------------------------------------------------------
// rendering
// ---------------------------------------------------------------------------------------------

function chip(label, value, tone) {
  const s = document.createElement('span');
  s.className = 'ai-chip' + (tone ? ' ' + tone : '');
  const b = document.createElement('b'); b.textContent = String(value);
  const t = document.createElement('i'); t.textContent = label;
  s.append(b, t);
  return s;
}

function renderCounts() {
  const host = $('ai-counts');
  host.textContent = '';
  const spellings = A.verbs.reduce((n, v) => n + (v.spellings ? v.spellings.length : 0), 0);
  const unoffered = A.verbs.filter((v) => !v.offered).length;
  const bodiless  = A.verbs.filter((v) => v.needsBody === false).length;
  host.append(chip('verbs', A.verbs.length));
  host.append(chip('spellings', spellings));
  host.append(chip('no body needed', bodiless));
  // The one count worth a colour: these are dispatchable and the model is never told they exist.
  host.append(chip('nothing offers', unoffered, unoffered > 0 ? 'warn' : ''));

  $('ai-health').textContent = A.err ? 'catalog unreadable' : (A.verbs.length ? '' : 'empty');
  $('ai-note').textContent = A.err;
}

function matches(v) {
  if (A.group && v.group !== A.group) return false;
  if (A.filter === 'offered'   && !v.offered) return false;
  if (A.filter === 'unoffered' && v.offered)  return false;
  if (A.filter === 'bodiless'  && v.needsBody !== false) return false;
  if (A.filter === 'tail'      && v.takesTail !== true)  return false;
  if (!A.q) return true;
  if (String(v.id || '').toLowerCase().includes(A.q)) return true;
  if (String(v.offered || '').toLowerCase().includes(A.q)) return true;
  return (v.spellings || []).some((s) => String(s).toLowerCase().includes(A.q));
}

function groupRow(name, n) {
  const tr = document.createElement('tr');
  tr.className = 'ai-group';
  const td = document.createElement('td');
  td.colSpan = 5;
  const b = document.createElement('b');
  b.textContent = name || 'no kind';
  const c = document.createElement('span');
  c.className = 'ai-group-n';
  c.textContent = String(n);
  td.append(b, c);
  const note = GROUP_NOTE[name];
  if (note) {
    const i = document.createElement('i');
    i.textContent = note;
    td.append(i);
  }
  tr.append(td);
  return tr;
}

function renderRows() {
  const host = $('ai-rows');
  host.textContent = '';
  const rows = A.verbs.filter(matches);
  $('ai-shown').textContent = rows.length === A.verbs.length
    ? `${A.verbs.length}`
    : `${rows.length} of ${A.verbs.length}`;

  // THE SERVER'S ORDER, with anything it did not name last rather than dropped: a verb whose group
  // this build does not know still has to reach the table, or the count above becomes a lie.
  const order = A.groups.slice();
  for (const v of rows) if (v.group && !order.includes(v.group)) order.push(v.group);
  const ordered = [];
  for (const g of order) for (const v of rows) if (v.group === g) ordered.push(v);
  for (const v of rows) if (!v.group) ordered.push(v);

  let drawn = '';
  for (const v of ordered) {
    if ((v.group || '') !== drawn) {
      drawn = v.group || '';
      host.append(groupRow(drawn, ordered.filter((x) => (x.group || '') === drawn).length));
    }

    const tr = document.createElement('tr');
    if (!v.offered) tr.className = 'ai-unoffered';

    const id = document.createElement('td');
    id.className = 'ai-id';
    id.textContent = v.id || '';
    tr.append(id);

    const off = document.createElement('td');
    if (v.offered) {
      off.textContent = v.offered;
    } else {
      // A DASH IS NOT A NAME. Said in words, because "dispatchable but never offered" is the state
      // `Change Outfit` has a finished prompt paragraph waiting on.
      off.className = 'ai-dash';
      off.textContent = 'nothing offers it';
    }
    tr.append(off);

    // NOT yes/no. The question is what it COSTS, and the two answers are different situations:
    // a verb needing a body can only happen in person, one without it also works over a text.
    const body = document.createElement('td');
    body.className = 'ai-cell';
    body.textContent = v.needsBody === false ? 'works over a text too' : 'in person only';
    if (v.needsBody === false) body.classList.add('ai-yes');
    tr.append(body);

    const tail = document.createElement('td');
    tail.className = 'ai-cell';
    tail.textContent = v.takesTail === true
      ? (v.provider ? 'yes — picked from a live list' : 'yes — free text')
      : 'no — the tag stands alone';
    if (v.takesTail === true) tail.classList.add('ai-yes');
    tr.append(tail);

    const sp = document.createElement('td');
    sp.className = 'ai-spellings';
    sp.textContent = (v.spellings || []).join(', ') || '—';
    tr.append(sp);

    tr.className += ' ai-click';
    tr.onclick = () => { A.open = (A.open === v.id ? '' : v.id); renderRows(); };
    host.append(tr);

    if (A.open === v.id) host.append(detailRow(v));
  }

  if (rows.length === 0) {
    const tr = document.createElement('tr');
    const td = document.createElement('td');
    td.colSpan = 5;
    td.className = 'ai-empty';
    td.textContent = A.verbs.length ? 'nothing matches that' : 'no catalog — is the DLL running?';
    tr.append(td);
    host.append(tr);
  }
}

// submodules/actions/ joined as render_subcomponent joins it: numbered pieces in key order, each
// without its last newline, empty ones skipped. Null when the list or any file cannot be read -- a partial text would show
// "no paragraph" for a verb whose file simply failed.
export async function readActions() {
  try {
    const list = await getJSON('api/templates');
    const names = (list.files || []).map((f) => f.name)
      // api/templates lists only flat ASCII .tpl names (TemplateApi SafeName): a nested or .prompt piece is unseen here.
      .filter((n) => /^submodules\/actions\/\d[^/]*\.tpl$/.test(n))
      .sort((a, b) => {   // the engine's order: keys folded A-Z to a-z only, then compared
        const fold = (s) => s.replace(/[A-Z]/g, (c) => c.toLowerCase());
        const x = fold(a), y = fold(b);
        return x < y ? -1 : x > y ? 1 : 0;
      });
    if (!names.length) return null;
    const parts = [];
    for (const n of names) {
      const t = await getJSON('api/template?name=' + encodeURIComponent(n));
      if (typeof t.source !== 'string') return null;
      let s = t.source.replace(/\r\n/g, '\n');   // a BOM stays: the engine keeps it
      if (s.endsWith('\n')) s = s.slice(0, -1);
      if (s) parts.push(s);   // the engine joins only non-empty pieces
    }
    return parts.join('\n');
  } catch (e) {
    return null;
  }
}

// WHAT THE PROMPT SAYS ABOUT THIS VERB. Each verb's file gates its paragraph on the offered name;
// pulled out verbatim, because a paraphrase here is a second copy of the thing the model is told.
// THE BLOCK'S OWN `endif`, counted rather than searched for: a verb's file nests one gate inside
// another (Draw Weapon's paragraph cross-references Attack), so the first `{% endif %}` after the
// opener belongs to the INNER block. Taking it rendered Draw Weapon with a raw `{% if %}` in the
// middle of its sentence and gave Attack the cross-reference instead of its own paragraph.
//
// The opener is searched for at a LINE START for the same reason -- the nested one is mid-sentence,
// and matching it made `Attack` quote Draw Weapon.
function promptPara(offered) {
  if (!A.tpl || !offered) return '';
  const open = `{% if "${offered}" in profile.available_actions %}`;
  let at = A.tpl.indexOf('\n' + open);
  at = (at < 0) ? A.tpl.indexOf(open) : at + 1;      // fall back for a block on the first line
  if (at < 0) return '';

  let i = at + open.length;
  let depth = 1;
  let body = '';
  while (depth > 0) {
    const nextIf  = A.tpl.indexOf('{% if ', i);
    const nextEnd = A.tpl.indexOf('{% endif %}', i);
    if (nextEnd < 0) { body = A.tpl.slice(at + open.length); break; }
    if (nextIf >= 0 && nextIf < nextEnd) { depth += 1; i = nextIf + 6; continue; }
    depth -= 1;
    if (depth === 0) { body = A.tpl.slice(at + open.length, nextEnd); break; }
    i = nextEnd + 11;
  }
  // THE MARKUP GOES, THE PROSE STAYS. An inner gate's sentence is still something the model can be
  // told about this verb, so it is kept -- but `{% if … %}` on screen is template source leaking into
  // a pane whose whole job is showing the reader what the model reads. Comments go too.
  return body.replace(/\{#[\s\S]*?#\}/g, '').replace(/\{%[^%]*%\}/g, '').trim();
}

function line(host, label, text, cls) {
  const d = document.createElement('div');
  d.className = 'ai-det-line';
  const b = document.createElement('b'); b.textContent = label;
  const s = document.createElement('span'); s.textContent = text;
  if (cls) s.className = cls;
  d.append(b, s);
  host.append(d);
}

function detailRow(v) {
  const tr = document.createElement('tr');
  tr.className = 'ai-detail';
  const td = document.createElement('td');
  td.colSpan = 5;

  // WHEN IT IS OFFERED. The whole reason this pane exists: since the flip, a verb is on the menu
  // because these clauses are all true right now, not because a sheet named it.
  const cond = clauses(v.offer || {});
  const when = document.createElement('div');
  when.className = 'ai-det-block';
  const h = document.createElement('b');
  h.textContent = v.offered ? 'offered when' : 'nothing offers it — no name, so the model cannot write it';
  when.append(h);
  if (v.offered) {
    if (cond.length === 0) {
      const p = document.createElement('div');
      p.className = 'ai-det-cl';
      p.textContent = 'always — it asks nothing about the world';
      when.append(p);
    }
    for (const c of cond) {
      const p = document.createElement('div');
      p.className = 'ai-det-cl' + (c.no ? ' ai-det-no' : '');
      p.textContent = (c.no ? 'NOT ' : '') + c.text;
      when.append(p);
    }
    if (v.provider) {
      const p = document.createElement('div');
      p.className = 'ai-det-cl ai-det-also';
      p.textContent = '…and something to pick: the menu never names this one itself, a provider does';
      when.append(p);
    }
  }
  td.append(when);

  line(td, 'the tag', `[ACTION: ${v.offered || v.id}${v.takesTail ? ' <argument>' : ''}]`, 'ai-mono');

  const para = promptPara(v.offered);
  const pb = document.createElement('div');
  pb.className = 'ai-det-block';
  const ph = document.createElement('b'); ph.textContent = 'what the prompt tells them';
  pb.append(ph);
  const pp = document.createElement('div');
  pp.className = para ? 'ai-det-prompt' : 'ai-det-cl ai-det-none';
  pp.textContent = para || (A.tpl === null
    ? 'could not read submodules/actions'
    : 'nothing — the name is in the list and no paragraph explains it');
  pb.append(pp);
  td.append(pb);

  tr.append(td);
  return tr;
}

