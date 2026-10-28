// reactions.js — AI › Reactions: which events make somebody speak, who answers, and what they are
// asked. The reaction triggers (docs/design/reactions-as-triggers.md §6 step 7) over /api/reactions.
//
// A pane of the AI group, not a tab: ai.js owns the strip and hosts MARKUP. Every write is a trigger file in
// the player's overlay folder, which replaces a shipped or bundle trigger of its name whole; "reset" deletes
// that file and the one below answers again.
'use strict';

import { $, set } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';

export const MARKUP = `
      <div class="card ws-bar">
        <div class="card-head">
          <span>REACTION TRIGGERS</span>
          <span class="ai-hint">an event somebody sees can make them speak -- which ones, who answers, what they are asked</span>
          <span class="right" id="rx-status"></span>
          <button id="rx-refresh" type="button">refresh</button>
        </div>
        <div class="db-body">
          <div class="q-controls">
            <label><input id="rx-all" type="checkbox"> also show outcomes nothing answers yet</label>
            <input id="rx-search" type="text" placeholder="event, outcome or trigger">
            <span class="q-note" id="rx-note"></span>
          </div>
          <div class="q-note" id="rx-refused"></div>
        </div>
      </div>

      <div class="card grow ai-table-card">
        <div class="card-head">
          <span>TRIGGERS</span>
          <span class="ai-hint">click a row to edit it</span>
          <span class="right" id="rx-shown"></span>
        </div>
        <div class="db-body ai-scroll">
          <table class="ai-verbs">
            <thead>
              <tr><th>event</th><th>outcome</th><th>state</th><th>who answers</th><th>timing</th><th>trigger</th></tr>
            </thead>
            <tbody id="rx-rows"></tbody>
          </table>
        </div>
      </div>

      <div class="card rx-editor" id="rx-editor" hidden>
        <div class="card-head">
          <span id="rx-title"></span>
          <span class="right" id="rx-msg"></span>
        </div>
        <div class="db-body">
          <div class="rx-field">
            <b>description</b>
            <input id="rx-desc" type="text">
          </div>
          <div class="rx-field">
            <b>who answers, in order</b>
            <input id="rx-who" type="text" placeholder="partner, party">
            <div class="rx-chips" id="rx-who-chips"></div>
            <i>partner = who V is talking to · party = who travels with V · named = anybody named who saw it ·
               a role = the person it happened to</i>
          </div>
          <div class="rx-field">
            <b>timing</b>
            <label>merge window <input id="rx-window" type="number" min="0" max="600" step="1" class="rx-num"> seconds</label>
            <label><input id="rx-hold" type="checkbox"> wait for a fight to end first</label>
            <i>the first event reacts at once; more of this event within the window are merged, each one
               restarting it, and answered in one follow-up when it goes quiet · 0 = every event reacts at once</i>
          </div>
          <div class="rx-field">
            <b>what the reader is told</b>
            <textarea id="rx-content" rows="5"></textarea>
            <i>a template: {{ event_json.who }} is a field of the event; {% if reader.hardened %}...{% else %}...{% endif %}
               branches on the reader's nerve, {% if named %} on a named victim, {% if reader.role == "victim" %} on
               the reader's role. A reader whose line comes out empty says nothing.</i>
          </div>
          <div class="rx-field">
            <b>sample event, for the preview (optional)</b>
            <textarea id="rx-payload" rows="2" placeholder='{"who": "a Tyger Claws ganger"}'></textarea>
          </div>
          <div class="rx-buttons">
            <button id="rx-preview" type="button">preview</button>
            <button id="rx-save" type="button">save</button>
            <button id="rx-off" type="button">switch off</button>
            <button id="rx-reset" type="button">reset</button>
          </div>
          <div class="rx-preview" id="rx-prev"></div>
        </div>
      </div>
`;

const R = { view: null, err: '', open: '', all: false, q: '' };

export function wire() {
  $('rx-refresh').onclick = () => load();
  $('rx-all').onchange    = () => { R.all = $('rx-all').checked; renderRows(); };
  $('rx-search').oninput  = () => { R.q = $('rx-search').value.trim().toLowerCase(); renderRows(); };
  $('rx-preview').onclick = () => preview();
  $('rx-save').onclick    = () => save();
  $('rx-off').onclick     = () => write('api/reactions/remove', 'switched off');
  $('rx-reset').onclick   = () => write('api/reactions/reset', 'reset');
}

export async function load() {
  R.err = '';
  try {
    R.view = await getJSON('api/reactions');
    if (R.view && R.view.ok === false) { R.err = R.view.why || 'not loaded'; R.view = null; }
  } catch (e) {
    R.view = null;
    R.err = String((e && e.message) || e);
  }
  renderStatus();
  renderRows();
  if (R.open) openRow(R.open);
}

// ---------------------------------------------------------------------------------------------
// the table
// ---------------------------------------------------------------------------------------------

// Where a trigger's answer comes from, in words: whose file won, and whether it is switched off.
export function stateOf(t) {
  let s;
  if (t.layer === 'overlay') s = (t.below || []).length ? 'edited' : 'yours';
  else if (t.layer === 'nightcitynet.base') s = 'shipped';
  else s = 'from ' + t.layer;
  return t.enabled === false ? 'off (' + s + ')' : s;
}

// The name a new trigger on this outcome gets: what the converter named the shipped ones.
export const newName = (type, outcome) => (outcome ? type + '_' + outcome : type).replace(/\./g, '_');

// One entry per trigger, then (with `all`) one per declared outcome no trigger names, which save creates.
export function rowsOf(view, all) {
  const out = [];
  if (!view) return out;
  const types = view.types || {};
  const named = new Set();
  for (const t of view.triggers || []) {
    const type = (t.eventTypes || [])[0] || '';
    const ty = types[type] || {};
    named.add(type + '|' + (t.outcome || ''));
    out.push({
      key: 'trigger|' + t.name, trigger: t, type, outcome: t.outcome || '',
      title: ty.title || type, label: (ty.labels || {})[t.outcome] || t.outcome || '(any)',
      state: stateOf(t), participants: ty.participants || [],
    });
  }
  if (all) {
    for (const type of Object.keys(types).sort()) {
      const ty = types[type] || {};
      for (const outcome of ty.outcomes || []) {
        if (named.has(type + '|' + outcome)) continue;
        out.push({
          key: 'new|' + type + '|' + outcome, trigger: null, type, outcome,
          title: ty.title || type, label: (ty.labels || {})[outcome] || outcome || '(any)',
          state: 'none', participants: ty.participants || [],
        });
      }
    }
  }
  return out;
}

function renderStatus() {
  if (R.err) { set('rx-status', 'could not read the triggers: ' + R.err, 'bad'); return; }
  if (!R.view) { set('rx-status', ''); return; }
  const live = (R.view.triggers || []).filter((t) => t.enabled !== false).length;
  set('rx-status', live + ' answering · edits saved to ' + (R.view.overlayDir || 'no overlay folder'),
      R.view.overlayDir ? 'ok' : 'bad');
  const refused = R.view.overlayRefused || [];
  set('rx-refused', refused.length
    ? 'not loaded from your folder: ' + refused.map((r) => r.file + ' (' + r.why + ')').join(' · ') : '',
      refused.length ? 'bad' : '');
}

function renderRows() {
  const body = $('rx-rows');
  if (!body) return;
  body.textContent = '';
  const all = rowsOf(R.view, R.all);
  const shown = all.filter((o) => !R.q || [o.type, o.outcome, o.title, o.label, o.trigger ? o.trigger.name : '']
    .some((s) => String(s).toLowerCase().includes(R.q)));
  set('rx-shown', shown.length + ' of ' + all.length);
  set('rx-note', R.all ? 'an outcome with state "none" gets a new trigger on save' : '');
  if (!shown.length) {
    const tr = document.createElement('tr');
    const td = document.createElement('td');
    td.colSpan = 6; td.className = 'ai-empty';
    td.textContent = R.view ? 'nothing matches' : 'no triggers';
    tr.append(td); body.append(tr);
    return;
  }
  for (const o of shown) {
    const tr = document.createElement('tr');
    const off = !o.trigger || o.trigger.enabled === false;
    tr.className = 'ai-click' + (off ? ' ai-unoffered' : '') + (o.key === R.open ? ' rx-open' : '');
    tr.dataset.key = o.key;
    const cell = (text, cls) => { const td = document.createElement('td'); td.textContent = text; if (cls) td.className = cls; tr.append(td); };
    // The readable name first, the id small under it -- the id is what the files and the log say.
    const named = (text, id) => {
      const td = document.createElement('td');
      const b = document.createElement('div'); b.textContent = text;
      const s = document.createElement('div'); s.className = 'rx-id'; s.textContent = id || '(any)';
      td.append(b, s);
      tr.append(td);
    };
    named(o.title, o.type);
    named(o.label, o.outcome);
    cell(o.state, 'rx-state rx-' + o.state.split(' ')[0]);
    cell(o.trigger ? (o.trigger.who || []).join(' → ') : '—');
    cell(o.trigger ? timingOf(o.trigger) : '—');
    cell(o.trigger ? o.trigger.name : '—', 'rx-id');
    tr.onclick = () => openRow(o.key);
    body.append(tr);
  }
}

// A trigger's timing in words: what a reader of the table needs, not the two field names.
export function timingOf(t) {
  const w = Number(t && t.window_s) || 0;
  const base = w > 0 ? `first at once, then merged ${w} s` : 'every one at once';
  return t && t.holdInFight ? base + ', after any fight' : base;
}

// ---------------------------------------------------------------------------------------------
// the editor
// ---------------------------------------------------------------------------------------------

function current() {
  return rowsOf(R.view, true).find((o) => o.key === R.open) || null;
}

function openRow(key) {
  R.open = key;
  const o = current();
  $('rx-editor').hidden = !o;
  if (!o) return;
  const t = o.trigger;
  set('rx-title', o.title + ' — ' + o.label + '  (' + (t ? t.name + ', ' + t.layer : 'new: ' + newName(o.type, o.outcome)) +
      ') · ' + o.state);
  set('rx-msg', '');
  $('rx-desc').value = t ? (t.description || '') : o.label;
  $('rx-who').value = t ? (t.who || []).join(', ') : 'partner, party';
  const chips = $('rx-who-chips');
  chips.textContent = '';
  for (const opt of [...((R.view && R.view.pools) || []), ...o.participants]) {
    const b = document.createElement('button');
    b.type = 'button'; b.className = 'rx-chip'; b.textContent = '+ ' + opt;
    b.onclick = () => {
      const have = whoList();
      if (!have.includes(opt)) $('rx-who').value = [...have, opt].join(', ');
    };
    chips.append(b);
  }
  $('rx-window').value = String(t ? (Number(t.window_s) || 0) : 0);
  $('rx-hold').checked = !!(t && t.holdInFight);
  $('rx-content').value = t ? (t.content || '') : '';
  $('rx-off').disabled = !t || t.enabled === false;
  // Only the player's copy over somebody else's has something to go back to.
  $('rx-reset').disabled = !t || t.layer !== 'overlay' || !(t.below || []).length;
  $('rx-prev').textContent = '';
  for (const tr of $('rx-rows').childNodes || []) {
    if (tr.classList) tr.classList.toggle('rx-open', tr.dataset && tr.dataset.key === key);
  }
}

function whoList() {
  return $('rx-who').value.split(',').map((s) => s.trim()).filter(Boolean);
}

function payloadOrNull() {
  const raw = $('rx-payload').value.trim();
  if (!raw) return {};
  try { return JSON.parse(raw); } catch (e) { return null; }
}

// One line per reader as the server rendered it: who reads it, then what they are told.
export function readerOf(l) {
  const who = l.role ? 'the ' + l.role : 'anyone';
  return who + ', ' + (l.hardened ? 'hard' : 'soft') + (l.named ? ', named victim' : '');
}

async function preview() {
  const o = current();
  if (!o) return;
  const payload = payloadOrNull();
  if (payload === null) { set('rx-msg', 'the sample event is not valid JSON', 'bad'); return; }
  const body = { eventType: o.type, content: $('rx-content').value, payload };
  if (o.outcome) body.outcome = o.outcome;
  const r = await postJSON('api/reactions/preview', body);
  const host = $('rx-prev');
  host.textContent = '';
  if (!r || r.ok === false) { set('rx-msg', (r && (r.why || r.error)) || 'preview failed', 'bad'); return; }
  set('rx-msg', '');
  for (const l of r.lines || []) {
    const line = document.createElement('div');
    line.className = 'rx-prev-line';
    const b = document.createElement('b'); b.textContent = readerOf(l);
    const s = document.createElement('span');
    const silent = l.line === null || l.line === undefined;
    s.textContent = silent ? '(says nothing' + (l.why ? ': ' + l.why : '') + ')' : l.line;
    if (silent) s.className = 'ai-det-none';
    line.append(b, s);
    host.append(line);
  }
}

async function save() {
  const o = current();
  if (!o) return;
  const w = Number($('rx-window').value);
  if (!Number.isFinite(w) || w < 0 || w > 600) { set('rx-msg', 'the window is 0 to 600 seconds', 'bad'); return; }
  const who = whoList();
  if (!who.length) { set('rx-msg', 'somebody has to answer', 'bad'); return; }
  const content = $('rx-content').value;
  if (!content.trim()) { set('rx-msg', 'the reader has to be told something', 'bad'); return; }
  // Saving is answering: a trigger that was switched off is switched back on.
  const fields = { description: $('rx-desc').value, who, window_s: w, holdInFight: !!$('rx-hold').checked, content, enabled: true };
  await write('api/reactions/upsert', 'saved', fields);
}

// Every write answers {ok, why?, file?}.
async function write(path, done, fields) {
  const o = current();
  if (!o) return;
  const body = o.trigger ? { name: o.trigger.name }
                         : { name: newName(o.type, o.outcome), eventType: o.type, outcome: o.outcome };
  Object.assign(body, fields || {});
  const r = await postJSON(path, body);
  if (!r || r.ok === false) { set('rx-msg', (r && (r.why || r.error)) || 'refused', 'bad'); return; }
  // A new trigger is a trigger row from now on.
  if (!o.trigger) R.open = 'trigger|' + body.name;
  await load();   // reopens the row, which clears the message -- so it is set after
  set('rx-msg', done, 'ok');
}
