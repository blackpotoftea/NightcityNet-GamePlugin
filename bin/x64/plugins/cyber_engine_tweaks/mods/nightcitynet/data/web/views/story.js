// story.js — the NPC pane's world-state section: a person's ladders as the resolver sees them,
// what a fact changes, and what moves when you flip one. docs/design/story-graph.md §3.
//
// NOTHING HERE DECIDES WHETHER A CONDITION HOLDS. Every winner, reason and live value is the
// server's -- StoryContext's own ExplainJson -- and a what-if is two server answers compared, never
// a JavaScript evaluator. Editing is the author server's alone (`editable`), and every edit is the
// ws_edit command a person would type: dry run first, then apply.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';
import { drawTree } from './tree.js';
import { drawStoryGraph } from './story-graph.js';

export const WORLD = '__world';
const TIMEOUT_MS = 8000;
const VIEW_KEY = 'ncn.story.view';

// The graph is the view for looking and the default; the list is the debugging one. Which is a
// per-browser preference, so localStorage -- and a blocked store just means the default.
function savedView() {
  try { return (typeof localStorage !== 'undefined' && localStorage.getItem(VIEW_KEY)) === 'list' ? 'list' : 'graph'; }
  catch (e) { return 'graph'; }
}
function saveView(v) {
  try { if (typeof localStorage !== 'undefined') localStorage.setItem(VIEW_KEY, v); } catch (e) { /* a preference, not state */ }
}

const S = {
  status: null, index: null, byNid: new Map(), byKey: new Map(),
  nid: '', key: '', block: null, explain: null, base: null,
  mode: 'live', overrides: {}, spoilers: null, revealed: new Set(),
  view: savedView(), expanded: new Set(),
  fact: null, op: null, findings: null, note: '',
  seq: 0, busy: false, deps: { pick: () => {}, onIndex: () => {}, onBlock: () => {} },
};

export function setView(v) {
  S.view = v === 'list' ? 'list' : 'graph';
  saveView(S.view);
  render();
}

export function wire(deps) { S.deps = { ...S.deps, ...deps }; }

// ---- the index: who has a block ---------------------------------------------------------------

export function nameOf(nid) {
  if (nid === WORLD) return S.index ? 'World' : '';
  const r = S.byNid.get(nid);
  return r ? r.name : '';
}

export function people() {
  if (!S.index) return [];
  return [WORLD, ...S.byNid.keys()];
}

export function healthText() {
  if (!S.index) return '';
  const c = S.index.counts || {};
  const bits = [`story rev ${S.index.rev}`, `${c.blocks || 0} blocks`, `${c.facts || 0} facts`];
  const f = S.status && S.status.facts;
  if (f && S.status.server === 'dll') bits.push(f.swept ? `facts ${Math.round((f.ageMs || 0) / 1000)}s old` : 'facts not read yet');
  return bits.join(' · ');
}

export async function open() {
  if (S.busy) return;
  S.busy = true;
  const was = S.index ? S.index.hash : '';
  try {
    S.status = await getJSON('api/story/status', { timeoutMs: TIMEOUT_MS });
    if (S.spoilers === null) S.spoilers = !!S.status.editable;   // the author sees everything
    if (S.mode === 'live' && S.status.server !== 'dll') S.mode = 'empty';   // no live facts off-game
    const since = S.index ? `?since=${S.index.rev}` : '';
    const ix = await getJSON('api/story/index' + since, { timeoutMs: TIMEOUT_MS });
    if (!ix.unchanged) setIndex(ix);
    S.note = '';
  } catch (e) {
    S.note = storyWhy(e);
  } finally {
    S.busy = false;
  }
  S.deps.onIndex();
  // Picked before the index arrived, or the file moved under what is on screen: resolve and load
  // again. Keeping the old ladders under a new hash is what let a stale edit past the 409.
  const moved = !!was && !!S.index && S.index.hash !== was;
  if (S.nid && (moved || keyOf(S.nid) !== S.key)) { await show(S.nid); return; }
  render();
}

function keyOf(nid) {
  if (nid === WORLD) return 'world';
  const row = S.byNid.get(nid);
  return row ? row.key : '';
}

function defaultMode() {
  return S.status && S.status.server === 'dll' ? 'live' : 'empty';
}

function setIndex(ix) {
  S.index = ix;
  S.byNid = new Map();
  S.byKey = new Map();
  for (const b of ix.blocks || []) {
    if (b.key === 'world') continue;
    // A block the cast could not name still has a key the relation graph can meet it on.
    const nid = b.nid || b.key.toLowerCase();
    S.byNid.set(nid, { key: b.key, name: b.name || '' });
    S.byKey.set(b.key, nid);
  }
}

function storyWhy(e) {
  if (e && e.body && e.body.why) return e.body.why;
  if (e && e.status) return `server said ${e.status}: ${e.message}`;
  if (e && e.timeout) return `${e.message} — too many panel tabs open? (hazard 10)`;
  return `cannot reach the story routes (${(e && e.message) || e})`;
}

// ---- one person -------------------------------------------------------------------------------

export async function show(nid) {
  if ((nid || '') !== S.nid) S.expanded = new Set();   // each person starts collapsed to winners
  S.nid = nid || '';
  S.fact = null;
  S.op = null;
  S.findings = null;
  S.revealed = new Set();
  S.key = keyOf(S.nid);
  S.block = null; S.explain = null; S.base = null;
  render();
  if (!S.key) return;
  await load();
}

function setParam() {
  return Object.entries(S.overrides).map(([k, v]) => `${k}:${v}`).join(',');
}

async function load() {
  const seq = ++S.seq;
  const key = S.key;
  const npc = key === 'world' ? '' : key;
  const q = (set) => `api/story/explain?npc=${encodeURIComponent(npc)}&alt=${encodeURIComponent(npc)}` +
                     `&base=${encodeURIComponent(S.mode)}` + (set ? `&set=${encodeURIComponent(set)}` : '');
  try {
    const set = setParam();
    const [blk, ex, base] = await Promise.all([
      getJSON(`api/story/block?key=${encodeURIComponent(key)}`, { timeoutMs: TIMEOUT_MS }),
      getJSON(q(set), { timeoutMs: TIMEOUT_MS }),
      // THE WHAT-IF IS TWO ANSWERS COMPARED: with and without the overlay. Never evaluated here.
      set ? getJSON(q(''), { timeoutMs: TIMEOUT_MS }) : Promise.resolve(null),
    ]);
    if (seq !== S.seq) return;   // a later pick owns the pane
    S.block = blk.block; S.explain = ex; S.base = base;
    S.note = '';
    if (S.index && ex.rev && ex.rev !== S.index.rev) open();   // the file moved under us
  } catch (e) {
    if (seq !== S.seq) return;
    S.note = storyWhy(e);
  }
  render();
  S.deps.onBlock();   // the ledger's ladder links read this block
}

// ---- the join: structure (block) x resolution (explain) ----------------------------------------

const ladderKey = (dim, target) => `${dim}|${target || ''}`;

function explainLadders(ex, blockKey) {
  const out = new Map();
  if (!ex || !ex.blocks) return out;
  for (const b of ex.blocks) {
    if (blockKey === 'world' ? b.key !== 'world' : b.key === 'world') continue;
    for (const lad of b.ladders || []) out.set(ladderKey(lad.dim, lad.target), lad);
  }
  return out;
}

// ---- rendering --------------------------------------------------------------------------------

function node(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
}

function button(text, title, onclick) {
  const b = node('button', 's-btn', text);
  b.type = 'button';
  b.title = title;
  b.onclick = onclick;
  return b;
}

export function render() {
  const host = $('s-world');
  if (!host) return;
  host.textContent = '';
  if (S.note) host.append(node('div', 's-note', S.note));
  if (!S.index) {
    if (!S.note) host.append(node('div', 's-note', 'loading the story index…'));
    return;
  }
  host.append(bar());
  if (!S.nid) {
    if (S.findings) host.append(findingsCard());   // nobody picked: the whole file's findings
    return;
  }
  if (!S.key) {
    host.append(node('div', 's-empty', 'no story block — a stranger to V by construction'));
    return;
  }
  if (!S.block || !S.explain) { host.append(node('div', 's-note', 'loading…')); return; }
  if (S.op) host.append(opPanel());
  const moved = movedLadders();
  if (S.view === 'graph') {
    graphCard(host);
  } else {
    host.append(gateBanner());
    const exl = explainLadders(S.explain, S.key);
    host.append(node('div', 's-head', S.key === 'world' ? 'THE WORLD, UNSCOPED' : 'WORLD STATE'));
    for (const lad of S.block.ladders || []) host.append(ladderCard(lad, exl.get(ladderKey(lad.dim, lad.target)), moved));
  }
  if (S.key !== 'world') host.append(toldOfWorld(moved));
  if (S.fact) factCard(host);
  if (S.findings) host.append(findingsCard());
}

// The status line, the list | graph switch, and the what-if bar: base, overrides, spoilers.
function bar() {
  const b = node('div', 's-bar');
  const st = S.status || {};
  const facts = st.facts || {};
  const sw = node('span', 's-switch');
  for (const v of ['graph', 'list']) {
    const btn = button(v, v === 'list' ? 'every rung as text -- the debugging view, and where edits are made'
                                       : 'facts, ladders and people as a directed graph', () => setView(v));
    btn.className = 's-btn s-view' + (S.view === v ? ' active' : '');
    btn.dataset.view = v;
    sw.append(btn);
  }
  b.append(sw);
  if (S.view === 'graph' && S.block) {
    b.append(button('expand all', 'every rung of every ladder', () => {
      for (const lad of S.block.ladders || []) S.expanded.add(ladderKey(lad.dim, lad.target));
      render();
    }));
    b.append(button('collapse all', 'each ladder down to its winner', () => { S.expanded = new Set(); render(); }));
  }
  if (st.server === 'dll') {
    b.append(node('span', 's-dim', facts.swept ? `live facts ${Math.round((facts.ageMs || 0) / 1000)}s old` : 'no live facts read yet'));
    b.append(button('refresh facts', 'read every fact now, on the next game frame', async () => {
      await postJSON('api/story/refresh', {});
      setTimeout(() => { open(); if (S.key) load(); }, 600);
    }));
  } else {
    const game = st.game ? (st.game.hash === S.index.hash ? 'game has this file' : `game has rev ${st.game.rev}, a DIFFERENT file`) : 'no game answering';
    b.append(node('span', 's-dim', `author server · ${game}`));
  }
  const sp = node('label', 's-dim');
  const cb = node('input');
  cb.type = 'checkbox';
  cb.checked = !!S.spoilers;
  cb.onchange = () => {
    S.spoilers = cb.checked;
    // The what-if lives behind spoilers: hidden, it must not go on answering.
    if (!S.spoilers && (Object.keys(S.overrides).length || S.mode !== defaultMode())) {
      S.overrides = {};
      S.mode = defaultMode();
      if (S.key) { load(); return; }
    }
    render();
  };
  sp.append(cb, node('span', '', ' spoilers'));
  b.append(sp);
  if (!S.spoilers) return b;

  const sel = node('select', 's-base');
  const modes = st.server === 'dll' ? ['live', 'empty'] : ['empty', ...(st.presets || []).map((p) => 'preset:' + p)];
  for (const m of modes) {
    const o = node('option', '', m);
    o.value = m;
    if (m === S.mode) o.selected = true;
    sel.append(o);
  }
  sel.onchange = () => { S.mode = sel.value; if (S.key) load(); };
  b.append(node('span', 's-dim', 'base'), sel);
  for (const [k, v] of Object.entries(S.overrides)) {
    b.append(button(`${k}=${v} ×`, 'drop this override', () => { delete S.overrides[k]; if (S.key) load(); }));
  }
  if (Object.keys(S.overrides).length) b.append(button('clear', 'drop every override', () => { S.overrides = {}; if (S.key) load(); }));
  if (st.editable) {
    b.append(button('validate', 'run validate_story over the repo file', loadFindings));
    if (S.key && S.key !== 'world') b.append(button('verify', 'ws_edit verify: the one-file survey', loadVerify));
  }
  return b;
}

// What a ladder SAYS: its winner, value and status -- or, for events, which rungs it lets through.
function outcome(lad) {
  if (lad.kind === 'events') return (lad.rungs || []).filter((r) => r.hit && r.allow).map((r) => r.i).join(',');
  return `${lad.winner}|${lad.value}|${lad.status}`;
}

// Ladders the overlay moved: this person's, and the world as they are told it (keyed `world:`).
function movedLadders() {
  const out = new Set();
  if (!S.base) return out;
  const scan = (blockKey, prefix) => {
    const was = explainLadders(S.base, blockKey);
    for (const [k, lad] of explainLadders(S.explain, blockKey)) {
      if (was.has(k) && outcome(was.get(k)) !== outcome(lad)) out.add(prefix + k);
    }
  };
  scan(S.key, '');
  if (S.key !== 'world') scan('world', 'world:');
  return out;
}

function gateBanner() {
  const ex = S.explain;
  const d = node('div', 's-gate');
  if (S.key === 'world') { d.textContent = 'nobody in particular: the world block resolves unscoped'; return d; }
  if (!ex.isChar) { d.textContent = 'not a character in world_state.json — a stranger'; return d; }
  if (!('knowsV' in ex)) {
    d.textContent = 'knew V before the game began (no knowsV rule)';
    return d;
  }
  d.classList.add(ex.met ? 's-met' : 's-unmet');
  d.append(node('span', '', ex.met ? 'has met V — ' : 'has NOT met V — V-relative ladders below are dropped; faction and relationships survive — '));
  d.append(cond(ex.knowsV));
  return d;
}

function ladderCard(lad, res, moved) {
  const k = ladderKey(lad.dim, lad.target);
  const card = node('div', 's-ladder' + (moved.has(k) ? ' s-moved' : ''));
  card.setAttribute('data-ladder', k);
  const title = lad.target ? `${lad.dim} → ${lad.target}` : lad.dim;
  const head = node('div', 's-lhead');
  head.append(node('span', 's-dim-name', title), node('span', 's-kind', lad.kind));
  if (res) head.append(node('span', 's-status s-' + (res.status || 'events'), res.status || (lad.kind === 'events' ? 'accumulates' : '')));
  if (moved.has(k)) head.append(node('span', 's-movedtag', 'moved by the what-if'));
  if (S.status && S.status.editable) {
    head.append(button('+ rung', 'insert a rung (ws_edit add)', () => addRungForm(card, lad)));
  }
  card.append(head);
  const byI = new Map(((res && res.rungs) || []).map((r) => [r.i, r]));
  for (const r of lad.rungs || []) card.append(rungRow(lad, r, byI.get(r.i), res));
  return card;
}

const REASON = {
  unreached: 'unreached — first match wins',
  'overridden:not-met': 'dropped — has not met V',
  'withheld:default-deny': 'withheld — default deny',
  'withheld:not-met': 'withheld — has not met V',
  'withheld:not-listed': 'withheld — not on the list',
};

function rungRow(lad, r, got, res) {
  const winner = res && res.winner === r.i;
  const row = node('div', 's-rung' + (winner ? ' s-win' : '') + (got && got.hit ? ' s-hit' : ''));
  const mark = node('span', 's-mark', winner ? '→' : (got && got.hit ? '✓' : ''));
  row.append(mark);
  row.append(cond(got ? got.when : r.when));
  const prose = r.prose === null || r.prose === undefined ? '' : String(r.prose);
  const veiled = !S.spoilers && !winner && !(got && got.hit && got.allow !== false) && !S.revealed.has(rungId(lad, r));
  const p = node('span', 's-prose' + (veiled ? ' s-veil' : ''), prose);
  if (veiled) { p.title = 'click to reveal'; p.onclick = () => { S.revealed.add(rungId(lad, r)); render(); }; }
  row.append(p);
  const why = got && (got.reason ? REASON[got.reason] || got.reason : (got.verdict && got.verdict !== 'INCLUDED' ? got.verdict : ''));
  if (why) row.append(node('span', 's-reason', why));
  if (r.knownBy !== undefined) row.append(node('span', 's-dim', 'told: ' + (Array.isArray(r.knownBy) ? r.knownBy.join(', ') : String(r.knownBy))));
  if (S.status && S.status.editable) row.append(editButtons(lad, r));
  return row;
}

const rungId = (lad, r) => `${lad.dim}|${lad.target || ''}|${r.i}`;

// A condition as chips. The NAME opens the fact card; the value flips an override (spoilers on).
const OP = { eq: '=', ne: '≠', gte: '≥', lte: '≤' };
function cond(n) {
  if (n === null || n === undefined) return node('span', 's-chip s-always', 'always');
  if (n.malformed) return node('span', 's-chip s-bad', 'malformed rule');
  for (const k of ['all', 'any']) {
    if (!n[k]) continue;
    const g = node('span', 's-group' + (n.hit === true ? ' s-true' : n.hit === false ? ' s-false' : ''));
    g.append(node('span', 's-dim', k === 'all' ? 'all(' : 'any('));
    n[k].forEach((c, i) => {
      if (i) g.append(node('span', 's-dim', k === 'all' ? ' ∧ ' : ' ∨ '));
      g.append(cond(c));
    });
    g.append(node('span', 's-dim', ')'));
    if (n.dead) g.append(node('span', 's-bad', ` dead: ${n.dead.join(', ')}`));
    return g;
  }
  const chip = node('span', 's-chip' + (n.hit === true ? ' s-true' : n.hit === false ? ' s-false' : '') + (n.neg ? ' s-neg' : ''));
  const name = node('span', 's-fact', n.fact);
  name.title = 'what does this fact change?';
  name.onclick = () => openFact(n.fact);
  chip.append(name, node('span', 's-op', ` ${OP[n.op] || n.op} ${n.value}`));
  if (n.live !== undefined) {
    const over = n.fact in S.overrides;
    const live = node('span', 's-live' + (over ? ' s-over' : ''), ` now ${n.live}`);
    if (S.spoilers) {
      live.title = over ? 'drop the override' : 'what if it were otherwise?';
      live.onclick = () => {
        if (over) delete S.overrides[n.fact]; else S.overrides[n.fact] = n.live > 0 ? 0 : 1;
        load();
      };
    }
    chip.append(live);
  }
  return chip;
}

// ---- the graph view ------------------------------------------------------------------------------

// The same join the list renders -- structure from the block, resolution from ExplainJson -- shaped
// for story-graph.js. A ladder starts collapsed to its winner; an events ladder to what it includes.
function graphModel() {
  const exl = explainLadders(S.explain, S.key);
  const moved = movedLadders();
  const ladders = (S.block.ladders || []).map((lad) => {
    const k = ladderKey(lad.dim, lad.target);
    const res = exl.get(k) || {};
    const byI = new Map((res.rungs || []).map((r) => [r.i, r]));
    return {
      key: k, title: lad.target ? `${lad.dim} → ${lad.target}` : lad.dim, kind: lad.kind,
      targetNid: lad.nid || '', targetLabel: lad.target || '',
      dominated: S.key !== 'world' && lad.survivesStranger === false,
      expanded: S.expanded.has(k), moved: moved.has(k), status: res.status || '',
      rungs: (lad.rungs || []).map((r) => {
        const got = byI.get(r.i) || {};
        const winner = lad.kind === 'events' ? !!(got.hit && got.allow) : res.winner === r.i;
        return { i: r.i, when: got.when !== undefined ? got.when : r.when, hit: !!got.hit, winner,
                 reason: got.reason || '', prose: r.prose === null || r.prose === undefined ? '' : String(r.prose),
                 veiled: !S.spoilers && !winner && !S.revealed.has(rungId(lad, r)) };
      }),
    };
  });
  const ex = S.explain;
  return {
    person: { label: S.key === 'world' ? 'World' : (nameOf(S.nid) || S.key) },
    gate: S.key === 'world' || !ex.isChar ? null : { has: 'knowsV' in ex, met: !!ex.met, when: ex.knowsV },
    ladders, overrides: S.overrides, spoilers: S.spoilers,
  };
}

// Appended BEFORE it draws: the layout is measured into the box, and a detached box measures 0.
function graphCard(host) {
  const box = node('div', 's-graphbox');
  host.append(box);
  const g = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  g.setAttribute('class', 's-graph');
  box.append(g);
  box.append(node('div', 's-dim', 'facts → ladders → who it is about.  ★ winner · ✓ holds · dashed = does not hold · '
                                + 'blunt end = "has NOT happened" · ∧/∨ = all/any.  Click a ladder to open it, a fact '
                                + 'name for what it changes' + (S.spoilers ? ', its dot to flip it.' : '.')));
  drawStoryGraph(g, box, graphModel(), {
    fact: (name) => openFact(name),
    flip: (name, live) => {
      if (name in S.overrides) delete S.overrides[name]; else S.overrides[name] = live > 0 ? 0 : 1;
      load();
    },
    toggle: (k) => { if (S.expanded.has(k)) S.expanded.delete(k); else S.expanded.add(k); render(); },
    pick: (nid) => S.deps.pick(nid),
    reveal: (k, i) => { S.revealed.add(`${k}|${i}`); render(); },
  });
}

// The world block as THIS person is told it.
function toldOfWorld(moved) {
  const box = node('div', 's-told');
  box.append(node('div', 's-head', 'WHAT THEY ARE TOLD OF THE WORLD'));
  const w = (S.explain.blocks || []).find((b) => b.key === 'world');
  if (!w) return box;
  for (const lad of w.ladders || []) {
    const k = 'world:' + ladderKey(lad.dim, lad.target);
    const line = node('div', 's-rung' + (moved.has(k) ? ' s-moved' : ''));
    line.append(node('span', 's-dim-name', lad.dim));
    if (lad.kind === 'events') {
      const texts = (lad.rungs || []).filter((r) => r.hit && r.allow).map((r) => r.text);
      line.append(node('span', 's-prose', texts.length ? texts.join(' · ') : '(nothing they have been told)'));
    } else {
      // Only a RESOLVED value is told: ExplainJson keeps a withheld winner's prose, the prompt does not.
      const told = lad.status === 'resolved' && typeof lad.value === 'string';
      line.append(node('span', 's-prose', told ? lad.value : `(${lad.status})`));
    }
    box.append(line);
  }
  return box;
}

// ---- the fact card: what one fact changes, across the cast --------------------------------------

async function openFact(name) {
  try {
    S.fact = await getJSON(`api/story/fact?name=${encodeURIComponent(name)}`, { timeoutMs: TIMEOUT_MS });
  } catch (e) {
    S.fact = { ok: false, name, why: storyWhy(e) };
  }
  render();
}

// Appended BEFORE it draws, like graphCard: a detached box measures 0.
function factCard(host) {
  const f = S.fact;
  const card = node('div', 's-factcard');
  host.append(card);
  const head = node('div', 's-lhead');
  const live = f.live && f.live.swept ? (f.live.known ? ` = ${f.live.value} now` : ' — could not be read') : '';
  head.append(node('span', 's-dim-name', `${f.name}${live}`), button('close', 'close the fact card', () => { S.fact = null; render(); }));
  card.append(head);
  if (!f.ok) { card.append(node('div', 's-note', f.why || 'no rung reads this fact')); return; }
  const byBlock = new Map();
  for (const r of f.reads || []) {
    if (!byBlock.has(r.block)) byBlock.set(r.block, []);
    byBlock.get(r.block).push(r);
  }
  const box = node('div', 's-factbox');
  const g = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  g.setAttribute('class', 'r-graph');
  box.append(g);
  card.append(box);
  drawTree(g, box, {
    root: f.name,
    groups: [...byBlock.entries()].map(([block, reads]) => ({
      label: block === 'world' ? 'WORLD' : (nameOf(S.byKey.get(block)) || block),
      cls: 'rt-other',
      rows: reads.map((r) => ({
        id: `${block}|${r.dim}|${r.target || ''}|${r.i}`,
        label: `${r.dim}${r.target ? '[' + r.target + ']' : ''} #${r.i} ${OP[r.op] || r.op} ${r.value}${r.neg ? ' (not)' : ''}${r.dead ? ' (dead)' : ''}`,
        onClick: () => S.deps.pick(block === 'world' ? WORLD : S.byKey.get(block)),
      })),
    })),
  });
}

// ---- the author's door: ws_edit, dry run first ------------------------------------------------

function dimPath(lad) { return lad.target ? `relationships/${lad.target}` : lad.dim; }

function editButtons(lad, r) {
  const d = node('span', 's-edit');
  const base = { character: S.key, dim: dimPath(lad), index: r.i };
  d.append(button('✎', 'replace the prose (ws_edit set)', () => proseForm(lad, r)));
  if (r.i > 0) d.append(button('▲', 'move up -- on a state ladder this changes which one wins', () => propose('move', { ...base, to: r.i - 1 })));
  if (r.i < (lad.rungs || []).length - 1) d.append(button('▼', 'move down', () => propose('move', { ...base, to: r.i + 1 })));
  d.append(button('⚑', 'change the condition (ws_edit gate)', () => gateForm(lad, r)));
  d.append(button('✕', 'remove the rung (ws_edit drop)', () => propose('drop', base)));
  return d;
}

function formHost(title) {
  const f = node('div', 's-form');
  f.append(node('div', 's-head', title));
  S.op = { form: f };
  render();
  return f;
}

function proseForm(lad, r) {
  const f = formHost(`${S.key}.${dimPath(lad)}[${r.i}] — new prose`);
  const ta = node('textarea', 's-text');
  ta.value = r.prose || '';
  f.append(ta, button('preview', 'ws_edit set --dry-run', () =>
    propose('set', { character: S.key, dim: dimPath(lad), index: r.i, text: ta.value })));
  f.append(button('cancel', '', () => { S.op = null; render(); }));
}

function gateForm(lad, r) {
  const f = formHost(`${S.key}.${dimPath(lad)}[${r.i}] — condition`);
  const mode = node('select');
  for (const m of ['fact', 'and', 'or', 'clear']) { const o = node('option', '', m); o.value = m; mode.append(o); }
  const fact = node('input'); fact.placeholder = 'fact_name';
  const op = node('select');
  for (const m of ['eq', 'ne', 'gte', 'lte']) { const o = node('option', '', m); o.value = m; op.append(o); }
  const val = node('input'); val.value = '1'; val.size = 4;
  f.append(mode, fact, op, val, button('preview', 'ws_edit gate --dry-run', () =>
    propose('gate', { character: S.key, dim: dimPath(lad), index: r.i, mode: mode.value,
                      fact: fact.value.trim(), op: op.value, value: Number(val.value) || 0 })));
  f.append(button('cancel', '', () => { S.op = null; render(); }));
}

function addRungForm(card, lad) {
  const f = formHost(`${S.key}.${dimPath(lad)} — a new rung`);
  const at = node('select');
  for (const m of ['0', 'end']) { const o = node('option', '', m === '0' ? 'at the top' : 'at the end'); o.value = m; at.append(o); }
  const fact = node('input'); fact.placeholder = 'fact_name (empty = unconditional)';
  const ta = node('textarea', 's-text'); ta.placeholder = 'the prose';
  f.append(at, fact, ta, button('preview', 'ws_edit add --dry-run', () => {
    const rung = {};
    if (fact.value.trim()) rung.fact = fact.value.trim();
    rung[lad.kind === 'events' ? 'text' : 'is'] = ta.value;
    propose('add', { character: S.key, dim: dimPath(lad), at: at.value, rung });
  }));
  f.append(button('cancel', '', () => { S.op = null; render(); }));
}

async function propose(op, args) {
  const body = { op, args, base: S.index.hash, dry: true };
  const res = await postJSON('api/story/op', body);
  if (await stale(res)) return;
  S.op = { body, res };
  render();
}

async function apply() {
  const body = { ...S.op.body, dry: false };
  const res = await postJSON('api/story/op', body);
  if (res.ok) {
    S.op = null;
    await open();   // the hash moved, so this reloads the ladders too
    return;
  }
  if (await stale(res)) return;
  S.op = { body: S.op.body, res };
  render();
}

// THE FILE MOVED UNDER THE VIEW (409). The op named rungs by index against the old file, so it is
// dropped, not retried: reload, and make the author look again.
async function stale(res) {
  if (!res || !res.hash || !S.index || res.hash === S.index.hash) return false;
  S.op = null;
  await open();
  S.note = 'world_state.json changed on disk — the ladders are reloaded; look again before you edit';
  render();
  return true;
}

function opPanel() {
  if (S.op.form) return S.op.form;
  const p = node('div', 's-oppanel');
  const res = S.op.res || {};
  p.append(node('div', 's-head', `ws_edit ${S.op.body.op}${res.dry ? ' --dry-run' : ''} — ${res.ok ? 'would do this' : 'refused'}`));
  p.append(node('pre', 's-out', [res.out, res.err, res.why].filter(Boolean).join('\n')));
  if (res.ok && res.dry) p.append(button('apply', 'run it for real', apply));
  p.append(button('cancel', '', () => { S.op = null; render(); }));
  return p;
}

async function loadFindings() {
  try {
    const j = await getJSON('api/story/validate', { timeoutMs: 120000 });
    S.findings = { errors: j.errors || [], warns: j.warns || [] };   // filtered to the person at render
  } catch (e) {
    S.findings = { errors: [], warns: [], why: storyWhy(e) };
  }
  render();
}

async function loadVerify() {
  try {
    const j = await getJSON(`api/story/verify?key=${encodeURIComponent(S.key)}`, { timeoutMs: 120000 });
    S.findings = { report: j.report || j.out || j.err || '(no report)' };
  } catch (e) {
    S.findings = { why: storyWhy(e) };
  }
  render();
}

function findingsCard() {
  const f = S.findings;
  const card = node('div', 's-factcard');
  const head = node('div', 's-lhead');
  head.append(node('span', 's-dim-name', f.report !== undefined ? 'ws_edit verify' : `validate_story — ${S.key || 'all'}`),
              button('close', '', () => { S.findings = null; render(); }));
  card.append(head);
  if (f.why) card.append(node('div', 's-note', f.why));
  if (f.report !== undefined) { card.append(node('pre', 's-out', f.report)); return card; }
  const mine = (x) => !S.key || x.block === S.key;
  const errors = (f.errors || []).filter(mine), warns = (f.warns || []).filter(mine);
  for (const [lvl, list] of [['error', errors], ['warn', warns]]) {
    for (const x of list) card.append(node('div', 's-finding s-' + lvl, `${x.code} ${x.where}: ${x.msg}`));
  }
  if (!errors.length && !warns.length && !f.why) card.append(node('div', 's-dim', 'nothing for this block'));
  const elsewhere = (f.errors || []).length + (f.warns || []).length - errors.length - warns.length;
  if (elsewhere) card.append(node('div', 's-dim', `${elsewhere} more elsewhere in the file — pick nobody to see them`));
  return card;
}

// ---- from the relationship ledger: up to the ladder -------------------------------------------

// Only for the person whose block is loaded: the ledger is built before a pick's block arrives, and
// is built again by onBlock once it has.
export function ladderLink(egoNid, targetNid) {
  if (!S.block || S.nid !== egoNid) return null;
  const lad = (S.block.ladders || []).find((l) => l.kind === 'relationship' && l.nid === targetNid);
  if (!lad) return null;
  const k = ladderKey(lad.dim, lad.target);
  return button('ladder ↑', 'the authored ladder for this pair, in the world-state section', () => {
    if (S.view === 'graph' && !S.expanded.has(k)) { S.expanded.add(k); render(); }
    const el = findLadder($('s-world'), k);
    if (el && el.scrollIntoView) el.scrollIntoView({ block: 'center' });
  });
}

// A list card or a graph group, anywhere under the section.
function findLadder(root, k) {
  for (const c of (root && root.childNodes) || []) {
    if (c.getAttribute && c.getAttribute('data-ladder') === k) return c;
    const hit = findLadder(c, k);
    if (hit) return hit;
  }
  return null;
}

// TEST SEAMS. Nothing in the app calls them.
export function setForTests(state) { Object.assign(S, state); if (state.index) setIndex(state.index); }
export function stateForTests() { return S; }
