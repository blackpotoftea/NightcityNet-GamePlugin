// prompts-preview.js — the Prompts tab's right-hand card: what the open file adds to a prompt that was really
// sent, rendered on that turn's own variables, and the history of what each save replaced.
// Design: docs/design/prompt-editor.md §4.3, §4.4, §4.6, §4.7.
//
// Every turn in the list is marked with how this file stood on it (api/template/reach): it added text, it ran
// and said nothing, or the turn never pulled it in. The pane then says which, in words, with the condition
// that decided it -- a blank pane or a raw engine error explained nothing.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';
import { lineDiff, diffCounts } from '../core/linediff.js';
import { leadingCondition, guardOf, missingVariable } from '../core/tplcond.js';

export const MARKUP = `
      <div class="card side pp-card">
        <div class="card-head"><span>PREVIEW</span><span class="right" id="pp-tabs">
          <button class="pp-tab active" id="pp-tab-preview" type="button">TURN</button>
          <button class="pp-tab" id="pp-tab-history" type="button">HISTORY</button>
        </span></div>
        <div class="pp-pane" id="pp-preview">
          <div class="pp-line dim" id="pp-reach">open a template to see what it adds to the prompts V's turns really sent</div>
          <div class="pp-bar"><select id="pp-turn" disabled></select></div>
          <div class="pp-head" id="pp-head" hidden></div>
          <div class="pp-line" id="pp-trust" hidden></div>
          <div class="pp-views" id="pp-views" hidden>
            <button class="pp-tab active" id="pp-view-rendered" type="button">RENDERED</button>
            <button class="pp-tab" id="pp-view-changes" type="button">CHANGES</button>
          </div>
          <div class="pp-out" id="pp-out"></div>
        </div>
        <div class="pp-pane" id="pp-history" hidden>
          <div class="pp-line dim" id="pp-hist-why"></div>
          <div class="pp-hist" id="pp-hist"></div>
          <div class="pp-bar"><button class="npc-edit" id="pp-load" type="button" hidden>LOAD INTO EDITOR</button></div>
          <div class="pp-out" id="pp-hist-out"></div>
        </div>
      </div>`;

const kTurns = 60;
const kMark = { text: '✓', empty: '∅', skipped: '–', failed: '!', unread: '?' };

let host = null;       // { current(), saved(), buffer(), canLoad(), load(text) } from prompts.js
let reach = null;      // the last api/template/reach answer, for host.current()
let guard = null;      // {by, cond}: the include branch that pulls the file in, when one file does
let ownCond = null;    // the condition the whole file sits inside, if it does
let view = 'rendered';
let last = null;       // the last preview answer, so a view switch redraws without asking again
let picked = null;     // the history copy on screen: {stamp, source}
let seq = 0;           // the late preview answer loses
let reachSeq = 0;
let histSeq = 0;
let editTimer = 0;

export function wirePreview(h) {
  host = h;
  $('pp-turn').onchange = () => run();
  $('pp-tab-preview').onclick = () => tab('preview');
  $('pp-tab-history').onclick = () => tab('history');
  $('pp-view-rendered').onclick = () => setView('rendered');
  $('pp-view-changes').onclick = () => setView('changes');
  $('pp-load').onclick = () => {
    if (picked && host.canLoad()) host.load(picked.source);
    else $('pp-hist-why').textContent = 'press EDIT first: LOAD replaces the buffer, and SAVE then checks it like any edit';
  };
}

function tab(which) {
  $('pp-preview').hidden = which !== 'preview';
  $('pp-history').hidden = which !== 'history';
  $('pp-tab-preview').classList.toggle('active', which === 'preview');
  $('pp-tab-history').classList.toggle('active', which === 'history');
  if (which === 'history') loadHistory();
}

function setView(which) {
  view = which;
  $('pp-view-rendered').classList.toggle('active', which === 'rendered');
  $('pp-view-changes').classList.toggle('active', which === 'changes');
  if (last) draw(last);
}

// The file was (re)loaded -- opened, saved, cancelled, or the tab revisited: everything on the card belonged
// to the last text, and the turns may have moved on.
export function onOpen(name) {
  seq++;
  histSeq++;
  picked = null;
  last = null;
  $('pp-hist-out').textContent = '';
  $('pp-load').hidden = true;
  clearResult();
  if (!$('pp-history').hidden) loadHistory();
  loadReach(name);
}

// The buffer was typed in: render it again once typing pauses.
export function onEdit() {
  clearTimeout(editTimer);
  editTimer = setTimeout(run, 400);
}

function clearResult() {
  $('pp-out').textContent = '';
  $('pp-head').textContent = '';
  $('pp-head').hidden = true;
  $('pp-trust').hidden = true;
  $('pp-views').hidden = true;
}

const base = (name) => name.slice(name.lastIndexOf('/') + 1);
const when = (t) => (t.ts || '').slice(5, 16).replace('T', ' ');

async function loadReach(name) {
  const mine = ++reachSeq;
  const sel = $('pp-turn');
  sel.textContent = '';
  sel.disabled = true;
  $('pp-reach').className = 'pp-line dim';
  $('pp-reach').textContent = 'checking ' + base(name) + ' against the last ' + kTurns + ' turns…';
  let r;
  try {
    r = await postJSON('api/template/reach', { name, limit: kTurns });
  } catch (e) {
    r = { ok: false, error: String((e && e.message) || e) };
  }
  if (mine !== reachSeq) return;
  reach = r;
  ownCond = leadingCondition(host.saved());
  guard = await findGuard(name, r);
  if (mine !== reachSeq) return;
  summarise(name, r);
  if (!r.ok || !r.reached || !(r.turns || []).length) return;
  for (const t of r.turns) {
    const o = document.createElement('option');
    o.value = t.session + '/' + t.requestId;
    o.textContent = (kMark[t.state] || '?') + '  ' + when(t) + ' · ' + (t.name || t.npcId) + ' · ' +
                    (t.channel || '') + ' · “' + (t.userInput || '').slice(0, 40) + '”';
    o.title = 'V: ' + (t.userInput || '') + '\nreply: ' + (t.reply || '');
    sel.append(o);
  }
  // The newest turn the file said something on; else the newest it ran on; else the newest.
  const pick = r.turns.find((t) => t.state === 'text') || r.turns.find((t) => t.state === 'empty') || r.turns[0];
  sel.value = pick.session + '/' + pick.requestId;
  sel.disabled = false;
  run();
}

// One file includes it under a condition: that file and that condition, quoted.
async function findGuard(name, r) {
  const by = (r.includedBy || []).filter((f) => !f.startsWith('render_subcomponent('));
  if (by.length !== 1) return null;
  try {
    const src = await getJSON('api/template?name=' + encodeURIComponent(by[0]));
    const cond = guardOf(src.source || '', name) || guardOf(src.source || '', base(name));
    return cond ? { by: by[0], cond } : null;
  } catch (e) {
    console.warn('[prompts] could not read ' + by[0] + ' for its include condition:', (e && e.message) || e);
    return null;
  }
}

function summarise(name, r) {
  const el = $('pp-reach');
  const by = r.includedBy || [];
  const via = by.length ? '\npulled in by ' + by.join(', ') : '';
  if (!r.ok) {
    el.className = 'pp-line bad';
    el.textContent = 'could not check ' + base(name) + ': ' + (r.error || '?');
    return;
  }
  if (!r.reached) {
    el.textContent = base(name) + ' is not part of the dialogue prompt (dialogue.prompt never reaches it), ' +
                     'so no recorded turn shows it' + via;
    return;
  }
  const c = r.counts || {};
  const n = (r.turns || []).length;
  if (!n) {
    el.textContent = (r.note || 'no dialogue turns recorded yet') + via;
    return;
  }
  const parts = ['in ' + (c.text || 0) + ' of ' + n + ' recorded prompts it added text (' + kMark.text + ')'];
  if (c.empty) parts.push('on ' + c.empty + ' it ran and added nothing (' + kMark.empty + ')');
  if (c.skipped) parts.push('on ' + c.skipped + ' it was not pulled in (' + kMark.skipped + ')');
  if (c.failed) parts.push('on ' + c.failed + ' it was pulled in and failed (' + kMark.failed + ')');
  if (c.unread) parts.push('on ' + c.unread + ' it could not be decided (' + kMark.unread + ')');
  // Said only where every turn agrees, so the sentence is about what was measured.
  let why = '';
  if (c.skipped === n && guard && r.turns.every((t) => t.droppedBy === guard.by)) why = '\n' + guard.by + ' pulls it in only when ' + guard.cond + ' -- true on none of these turns';
  else if (c.empty === n && ownCond) why = '\nthe whole file sits inside {% if ' + ownCond + ' %} -- nothing came out on any of these turns';
  el.textContent = parts.join(' · ') + why + via;
}

async function run() {
  const name = host.current();
  const v = $('pp-turn').value;
  if (!name || !v) return;
  const [session, requestId] = v.split('/').map(Number);
  const mine = ++seq;
  let r;
  try {
    r = await postJSON('api/template/preview', { name, source: host.buffer(), session, requestId });
  } catch (e) {
    r = { ok: false, error: String((e && e.message) || e) };
  }
  if (mine !== seq) return;
  r.picked = ((reach && reach.turns) || []).find((t) => t.session === session && t.requestId === requestId) || {};
  last = r;
  draw(r);
}

function line(cls, text) {
  const d = document.createElement('div');
  d.className = cls;
  d.textContent = text;
  return d;
}

function draw(r) {
  const out = $('pp-out');
  out.textContent = '';
  if (!r.new || !r.old) {
    clearResult();
    out.append(line('pp-note bad', (r && r.error) || 'the preview failed'));
    return;
  }
  const name = r.name || host.current();
  const t = r.turn || {};
  const who = t.name || r.picked.name || 'this';
  const head = $('pp-head');
  head.hidden = false;
  head.textContent = '';
  head.append(line('pp-head-what', 'What ' + base(name) + ' adds to ' + who + "'s prompt"),
              line('pp-head-sub', when(t) + ' · ' + (r.picked.channel || '') + ' · mode ' + (r.mode || '?') +
                                  ' · V said “' + (r.picked.userInput || '') + '”'));
  drawTrust(r.replay);

  // Reach decided whether the turn pulled the file in (the includer rendered with the include marked), so a
  // file that renders alone on a turn that never included it is not passed off as part of that prompt.
  const state = r.picked.state;
  if (state === 'skipped' || state === 'unread') {
    $('pp-views').hidden = true;
    const note = line('pp-note', '');
    const dropped = guard && r.picked.droppedBy === guard.by;
    note.append(line('pp-note-big', state === 'skipped' ? 'Not part of this prompt.' : 'Cannot tell whether this prompt had it.'),
                line('', dropped ? guard.by + ' pulls this file in only when ' + guard.cond + ' -- not true on this turn.'
                                 : r.picked.why || ''));
    if (!r.old.ok) note.append(line('dim', 'rendered alone it fails too: ' + r.old.why));
    out.append(note);
    return;
  }
  if (!r.old.ok) {
    $('pp-views').hidden = true;
    const miss = missingVariable(r.old.why);
    out.append(line('pp-note bad', (state === 'failed' ? 'Pulled into this prompt, yet it does not render alone: '
                                                        : 'The saved file does not render on this turn: ') +
                                   (miss ? 'no ' + miss + ' -- ' : '') + r.old.why));
    return;
  }
  if (!r.new.ok) {
    $('pp-views').hidden = true;
    out.append(line('pp-note bad', 'Your edit does not render: ' + r.new.why));
    out.append(line('pp-line dim', 'the saved file renders this:'), pre(r.old.text));
    return;
  }

  const d = lineDiff(r.old.text || '', r.new.text || '');
  const { added, removed } = diffCounts(d.ops);
  const edited = added || removed;
  $('pp-views').hidden = false;
  $('pp-view-changes').textContent = edited ? 'CHANGES +' + added + ' −' + removed : 'CHANGES (none)';
  if (view === 'changes') {
    if (!edited) out.append(line('pp-note dim', 'No changes: your buffer renders the same text as the saved file on this turn.'));
    else renderDiff(out, d);
    return;
  }
  if (!(r.new.text || '').trim()) {
    const note = line('pp-note', '');
    // ownCond is the saved file's: said only while the buffer is that file.
    note.append(line('pp-note-big', 'Adds nothing on this turn.'),
                line('', ownCond && host.buffer() === host.saved()
                  ? 'The whole file sits inside {% if ' + ownCond + ' %} and nothing came out: false on this turn, or everything inside rendered blank.'
                  : 'It ran, and what it rendered was blank.'));
    out.append(note);
    return;
  }
  out.append(line('pp-line dim', (r.new.text || '').length + ' chars' + (edited ? ', with your edit' : '')), pre(r.new.text));
}

function drawTrust(replay) {
  const el = $('pp-trust');
  const verdict = replay && replay.verdict;
  el.hidden = false;
  el.className = 'pp-line ' + (verdict === 'same' || verdict === 'whitespace' ? 'good' : 'warn');
  el.textContent = verdict === 'same' ? '✓ matches what was sent: the saved templates rebuild this turn\'s prompt exactly'
    : verdict === 'whitespace' ? '✓ matches what was sent, apart from whitespace'
    : verdict === 'failed' ? '⚠ could not rebuild this turn\'s whole prompt: ' + ((replay && replay.why) || '?')
    : '⚠ not exactly what was sent: a template, a catalog or a relation changed since this turn, so this is today\'s version';
}

function pre(text) {
  const p = document.createElement('pre');
  p.className = 'pp-diff';
  p.textContent = text || '';
  return p;
}

function renderDiff(el, d) {
  if (d.capped) el.append(line('pp-line dim', 'too long to align: shown as one replace'));
  const p = document.createElement('pre');
  p.className = 'pp-diff';
  for (const o of d.ops) {
    const row = document.createElement('div');
    row.className = o.op === '+' ? 'pp-add' : o.op === '-' ? 'pp-del' : 'pp-eq';
    row.textContent = (o.op === '=' ? '  ' : o.op + ' ') + o.text;
    p.append(row);
  }
  el.append(p);
}

// The history pane: a copy (-) against the buffer (+), each line as text.
function renderCopyDiff(el, oldText, newText) {
  el.textContent = '';
  const d = lineDiff(oldText, newText);
  const { added, removed } = diffCounts(d.ops);
  el.append(line('pp-line dim', added || removed ? '+' + added + ' / -' + removed + ' lines' : 'no change'));
  renderDiff(el, d);
}

// A history stamp ("20261026-153012-123", UTC) as this browser's local time.
function stampLocal(s) {
  const n = (a, b) => Number(s.slice(a, b));
  const d = new Date(Date.UTC(n(0, 4), n(4, 6) - 1, n(6, 8), n(9, 11), n(11, 13), n(13, 15)));
  if (Number.isNaN(d.getTime())) return s;
  const p = (v) => String(v).padStart(2, '0');
  return d.getFullYear() + '-' + p(d.getMonth() + 1) + '-' + p(d.getDate()) + ' ' +
         p(d.getHours()) + ':' + p(d.getMinutes()) + ':' + p(d.getSeconds());
}

async function loadHistory() {
  const name = host.current();
  const list = $('pp-hist');
  list.textContent = '';
  if (!name) return;
  const mine = ++histSeq;
  let r;
  try {
    r = await getJSON('api/template/history?name=' + encodeURIComponent(name));
  } catch (e) {
    r = { copies: [], note: String((e && e.message) || e) };
  }
  if (mine !== histSeq) return;
  list.textContent = '';
  const copies = r.copies || [];
  $('pp-hist-why').textContent = r.note || (copies.length
    ? copies.length + ' saved cop' + (copies.length === 1 ? 'y' : 'ies') + ' -- what each panel save replaced'
    : 'no copies: ' + name + ' has not been saved from the panel');
  for (const c of copies) {
    const row = document.createElement('button');
    row.type = 'button';
    row.className = 'pr-file';
    const s = c.stamp || '';
    row.textContent = stampLocal(s) + '  ' + Math.max(1, Math.round((c.bytes || 0) / 1024)) + 'K';
    row.onclick = () => showCopy(name, s);
    list.append(row);
  }
}

async function showCopy(name, stamp) {
  const mine = ++histSeq;
  let r;
  try {
    r = await getJSON('api/template/history/one?name=' + encodeURIComponent(name) + '&stamp=' + encodeURIComponent(stamp));
  } catch (e) {
    $('pp-hist-why').textContent = 'could not read that copy: ' + ((e && e.message) || e);
    return;
  }
  if (mine !== histSeq) return;
  picked = { stamp, source: r.source || '' };
  $('pp-hist-why').textContent = 'the copy from ' + stampLocal(stamp) + ' (-) against the buffer (+)';
  renderCopyDiff($('pp-hist-out'), picked.source, host.buffer());
  $('pp-load').hidden = false;
}
