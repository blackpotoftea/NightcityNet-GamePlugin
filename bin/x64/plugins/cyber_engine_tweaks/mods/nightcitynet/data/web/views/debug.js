// debug.js — the data stores: pick one on the left, see it on the right.
//
// FIVE STORES THAT FAIL INDEPENDENTLY AND SILENTLY. The failure of a store is always ABSENCE: a
// memory DB that stopped being written still answers reads, a POI grid that never loaded makes
// "V wants coffee" resolve to nowhere, extraction being off leaves the graph empty. None of them
// raise anything -- they return less, which reads as a quiet day.
//
// LAYOUT: the list keeps every store's light visible at once (that is what catches the silent one),
// while the right pane splits into STATUS on top and CRUD below -- what the store holds, then what
// you can do to it. Two questions, two panes, never interleaved.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON, postBlob } from '../core/api.js';
import { MARKUP as REPORT_MARKUP, loadReportPlan, wireReport, saveFile } from './debug-report.js';
import { TABLE as PERSONS_TABLE, addPersonActions } from './db-persons.js';   // rename / clear / delete a stored person
import { drawMemory } from './perf-memory.js';   // the Performance Metrics pane's memory section
import { drawCapture } from './perf-capture.js';  // ...and its stutter list

// A GROUP, like AI: Stores is the first pane and Perf is beside it. Adding a pane is a row here
// plus a <div class="ws-pane" id="debug-pane-KEY"> in MARKUP; test_perf_pane.mjs holds the two
// halves together, because a row with no div is a button that reveals nothing.
export const PANES = [
  { key: 'stores', label: 'Stores' },
  { key: 'perf',   label: 'Performance Metrics' },
  { key: 'threads', label: 'Threads' },
  { key: 'report', label: 'Report' },
];

export const MARKUP = `
    <div class="ws-strip" id="debug-strip"></div>

    <div class="ws-pane db-group" id="debug-pane-stores">
    <div class="card side db-list">
      <div class="card-head"><span>STORES</span><span class="right" id="db-count">0</span></div>
      <div class="near" id="db-rows"></div>
      <div class="db-dir" id="db-dir"></div>
    </div>

    <div class="db-pane">
      <div class="card db-status">
        <div class="card-head">
          <span id="db-title">SELECT A STORE</span>
          <span class="right" id="db-bytes"></span>
          <button id="db-refresh" type="button">refresh</button>
        </div>
        <div class="db-body" id="db-status"></div>
      </div>

      <div class="card grow db-crud">
        <div class="card-head"><span>CRUD</span><span class="right" id="db-crud-note"></span></div>
        <div class="db-body">
          <div id="db-crud"></div>
          <!-- The graph browser is authored here rather than built in JS so its ids live in markup
               where check_js.ps1 can see them -- it reads $('gr-who') and friends and cannot follow
               an id assigned to an element at runtime. Shown only while the graph store is picked. -->
          <div id="gr-wrap" hidden>
            <div class="gr-bar">
              <select id="gr-who"></select>
              <button id="gr-reload" type="button">reload</button>
              <span id="gr-note" class="gr-note"></span>
            </div>
            <div id="gr-facts"></div>
          </div>

          <!-- The memory DB is the one store where the rows themselves are the answer. -->
          <div id="mem-wrap" hidden>
            <div class="gr-bar">
              <select id="mem-table"></select>
              <select id="mem-who"></select>
              <button id="mem-prev" type="button">prev</button>
              <button id="mem-next" type="button">next</button>
              <span id="mem-note" class="gr-note"></span>
            </div>
            <!-- A join, a count, a WHERE: the next question after "show me this table", and the
                 picker above cannot ask it. Read-only at the server (StoreApi.h).
                 ABOVE the row table on purpose: a 100-row page between the controls and this box
                 puts it off screen, and a debug tool you have to go looking for is one you forget
                 exists. -->
            <div class="gr-bar mem-sqlbar">
              <textarea id="mem-sql" rows="2" spellcheck="false"
                        placeholder="SELECT npc_id, COUNT(*) FROM memories GROUP BY npc_id  —  read-only"></textarea>
              <button id="mem-run" type="button">run</button>
              <span id="mem-sql-note" class="gr-note"></span>
            </div>
            <div id="mem-sql-rows"></div>

            <div id="mem-rows"></div>

          </div>

          <!-- The vector store has no resident index to list, so its question is not "what is in
               it" but "is it covering this save" and "why did recall return that". -->
          <div id="vec-wrap" hidden>
            <dl class="kv" id="vec-cover"></dl>
            <p class="db-note" id="vec-note"></p>
            <div class="gr-bar">
              <select id="vec-who"></select>
              <input id="vec-q" type="text" placeholder="ask it something, in the player's words">
              <button id="vec-run" type="button">explain</button>
              <span id="vec-status" class="gr-note"></span>
            </div>
            <div id="vec-hits"></div>
          </div>
        </div>
      </div>
    </div>
    </div>

    <div class="ws-pane" id="debug-pane-perf" hidden>
      <div class="card grow">
        <div class="card-head">
          <span>PERFORMANCE METRICS — where the frame went, Lua + DLL</span>
          <span class="right" id="perf-note"></span>
          <!-- Record/Stop arms the DLL recorder (both halves follow it); Clear starts the tree and the trace over;
               Strip is the in-game bar strip; Save downloads a zip to share, keys masked (frame-trace.md §6). -->
          <button id="perf-record" type="button" title="Start recording where the frame goes">Record</button>
          <button id="perf-clear" type="button" title="Start the tree and the frame trace over">Clear</button>
          <button id="perf-strip" type="button" title="Show the frame strip in the game">Strip</button>
          <button id="perf-save" type="button" title="Download a zip of this pane, the logs and the machine, keys masked, to share">Save</button>
          <!-- Its own line: perf-note is rewritten by the 1 s poll, which would wipe the save's answer. -->
          <span id="perf-save-note"></span>
        </div>
        <div class="db-body">
          <!-- The frame trace: the DLL's ring of frame lengths with our events marked (frame-trace.md §6). -->
          <h3>Frame trace</h3>
          <div class="trace" id="perf-trace"></div>
          <!-- The game process's RAM, VRAM and Lua heap (perf-memory.js), charted while this pane is open. -->
          <h3>Memory</h3>
          <div id="perf-mem-status"></div>
          <div class="trace mem-chart" id="perf-mem-chart"></div>
          <!-- Every frame over 50 ms the DLL kept, with what ran in it (perf-capture.js, frame-trace.md §11). -->
          <h3>Stutters</h3>
          <div id="perf-capture"></div>
          <!-- The frame budget: Lua's half from cet/debug/Perf.lua (the CET panel it had is gone), the DLL's
               nodes folded under the Lua region that calls them (frame-budget.md §1f). -->
          <h3>Frame budget — per job, against one 60 fps frame</h3>
          <div class="perf-rows perf-lua" id="perf-lua"></div>
          <!-- The DLL's own call tree: the flame graph, then the same rows by self time. -->
          <h3>DLL call tree</h3>
          <div class="flame" id="perf-flame"></div>
          <div class="perf-rows" id="perf-rows"></div>
        </div>
      </div>
    </div>

    <div class="ws-pane" id="debug-pane-threads" hidden>
      <div class="card grow">
        <div class="card-head">
          <span>THREADS — every thread in the game process</span>
          <span class="right" id="thr-note"></span>
          <button id="thr-refresh" type="button">refresh</button>
        </div>
        <div class="db-body">
          <div class="perf-rows" id="thr-mods"></div>
          <div class="perf-rows" id="thr-rows"></div>
        </div>
      </div>
    </div>
${REPORT_MARKUP}`;

// The strip keeps its own buttons rather than querying them back out of the document: one less
// selector to keep in step with the markup, and nothing here needs `dataset` or querySelectorAll.
const STRIP = [];

function buildStrip() {
  const host = $('debug-strip');
  host.textContent = '';
  STRIP.length = 0;
  for (const p of PANES) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'ws-pane-btn';
    b.textContent = p.label;
    b.onclick = () => {
      setPane(p.key);   // the Performance Metrics pane loads itself through resumePerfPoll
      if (p.key === 'threads') loadThreads();
      if (p.key === 'report') loadReportPlan();
    };
    STRIP.push({ key: p.key, el: b });
    host.append(b);
  }
}

// The Performance Metrics pane refreshes itself at the rate Lua pushes, and only while it is the pane on screen.
// Leaving the Debug tab stops it (app.js setTab); coming back resumes it on the pane left open.
let perfTimer = null;
let curPane = null;

export function stopPerfPoll() {
  if (perfTimer) { clearInterval(perfTimer); perfTimer = null; }
}

export function resumePerfPoll() {
  stopPerfPoll();
  if (curPane === 'perf' && typeof setInterval === 'function') {
    loadPerf();
    perfTimer = setInterval(() => { if (!document.hidden) loadPerf(); }, 1000);
  }
}

function setPane(key) {
  curPane = key;
  resumePerfPoll();
  for (const s of STRIP) {
    s.el.className = 'ws-pane-btn' + (s.key === key ? ' active' : '');
  }
  for (const p of PANES) {
    const host = $('debug-pane-' + p.key);
    if (host) host.hidden = (p.key !== key);
  }
}

// ---- the flame graph ---------------------------------------------------------------------------
//
// The tree in /api/perf is the DLL's game-thread scopes; Lua's half is reported beside it.
//
// A cell sits under its parent's span: x and width are % of the ROOT, children pack left to right
// from the parent's x, and a parent's uncovered remainder is its self time.
function layout(node, depth, x, rootUs, out) {
  if (!node || typeof node !== 'object') return 0;
  const total = Number(node.totalUs) || 0;
  const w = rootUs > 0 ? (total / rootUs) * 100 : 0;
  out.push({ node, depth, x, w });
  let cx = x;
  for (const k of node.children || []) cx += layout(k, depth + 1, cx, rootUs, out);
  return w;
}

function drawFlame(tree, rootUs, host) {
  const cells = [];
  layout(tree, 0, 0, rootUs, cells);
  const rows = new Map();
  for (const c of cells) {
    if (!rows.has(c.depth)) {
      const r = document.createElement('div');
      r.className = 'flame-row';
      rows.set(c.depth, r);
      host.append(r);
    }
    const total = Number(c.node.totalUs) || 0;
    const self  = Number(c.node.selfUs) || 0;
    const el = document.createElement('div');
    el.className = 'flame-cell';
    el.style.left  = c.x + '%';
    // A hairline so a ~0 node is findable, but never past the right edge.
    el.style.width = Math.min(Math.max(c.w, 0.15), Math.max(100 - c.x, 0.15)) + '%';
    el.title = `${c.node.name}  ${(total / 1000).toFixed(3)} ms total · `
             + `${(self / 1000).toFixed(3)} ms self · ${c.node.calls || 0} calls`;
    el.textContent = `${c.node.name} ${(total / 1000).toFixed(2)}ms`;
    rows.get(c.depth).append(el);
  }
}

// Ours against the whole game thread (game + CET Lua + us), per frame so it reads beside the fps.
export function perfHeadline(tree) {
  const ours   = Number(tree.totalUs) || 0;
  const cpu    = Number(tree.threadCpuUs) || 0;
  const wall   = Number(tree.wallUs) || 0;
  const frames = Number(tree.frames) || 0;
  if (frames <= 0 || cpu <= 0) return `${(ours / 1000).toFixed(1)} ms in the DLL since reset`;
  const per = (us) => (us / frames / 1000).toFixed(2);
  const fps = wall > 0 ? (frames * 1e6 / wall).toFixed(0) : '?';
  return `DLL ${per(ours)} ms/frame of the game thread's ${per(cpu)} ms CPU `
       + `(${(100 * ours / cpu).toFixed(1)}%) · ${per(wall)} ms/frame wall · ${fps} fps · ${frames} frames`;
}

// The frame budget's bars: share of one 60 fps frame.
const AMBER_PCT = 3.0;
const RED_PCT   = 10.0;
// How many of a small-steps row's names are listed under it -- Perf.SMALL_LISTED.
const SMALL_LISTED = 10;

function luaLine(host, text, cls) {
  const el = document.createElement('div');
  el.className = 'perf-row' + (cls ? ' ' + cls : '');
  el.textContent = text;
  host.append(el);
}

const f = (v, d) => (Number(v) || 0).toFixed(d);
const pad = (s, n) => String(s).padStart(n);

// Lua's half, as cet/debug/Perf.lua shapes it: verdict, hitches, longest frames, one table where a
// [dll] row breaks down the Lua row above it. This is the frame budget's only read-out.
export function renderLua(lua, ageMs) {
  const host = $('perf-lua');
  host.textContent = '';
  if (!lua) {
    luaLine(host, 'Lua half: nothing pushed yet — needs a session running with this build', 'dim');
    return;
  }
  if (!lua.on) {
    luaLine(host, 'Lua half: not recording', 'dim');
    return;
  }
  const s = lua.summary || {};
  const stale = ageMs > 3000 ? `  (last push ${f(ageMs / 1000, 0)}s ago — loading or paused)` : '';
  const verdict = Number(s.pct) || 0;
  luaLine(host, `LUA ${f(s.oursMs, 2)} ms/frame — ${f(s.pct, 0)}% of ${f(s.budgetMs, 1)} ms (60 fps)${stale}`,
          verdict >= RED_PCT ? 'red' : verdict >= AMBER_PCT ? 'amber' : '');
  luaLine(host, `${s.frames || 0} frames, ${f(s.wallS, 1)}s since ${s.since || 'reset'}`);
  const hitchPct = s.frames > 0 ? (100 * s.hitches / s.frames) : 0;
  luaLine(host, `over ${f(s.hitchMs, 0)} ms: ${s.hitches || 0} (${f(hitchPct, 1)}%)   `
              + `over ${f(s.stutterMs, 0)} ms: ${s.stutters || 0}   `
              + `worst ${f(s.worstMs, 1)} (Lua ${f(s.worstOursMs, 1)})`);

  const worst = Array.isArray(lua.worst) ? lua.worst : [];
  luaLine(host, `longest frames (${worst.length} shown of ${lua.kept || 0} kept):`);
  for (const w of worst) {
    const tail = w.kind === 'theirs' ? w.label : `${w.label} ${f(w.nameMs, 1)}`;
    const hooks = Number.isFinite(Number(w.hookMs)) && w.hookMs !== null && w.hookMs !== undefined
      ? `  hooks ${f(w.hookMs, 3)} (${w.hookCalls || 0}, max ${w.hookName || '-'} ${f(w.hookMaxMs, 3)})`
      : '';
    const hookShare = Number(w.frameMs) > 0 ? (Number(w.hookMs) || 0) / Number(w.frameMs) : 0;
    luaLine(host, `   ${pad(f(w.frameMs, 1), 7)} ms  Lua ${pad(f(w.oursMs, 2), 6)}  ${tail}${hooks}`,
            w.kind === 'ours' || hookShare >= 0.5 ? 'red'
              : w.kind === 'partly' || hookShare >= 0.2 ? 'amber' : 'dim');
  }

  const rows = Array.isArray(lua.rows) ? lua.rows : [];
  luaLine(host, '');
  luaLine(host, `${'name'.padEnd(34)} ${pad('%frame', 7)} ${pad('ms/frame', 9)} ${pad('self', 8)} `
              + `${pad('c/frame', 8)} ${pad('ms/call', 8)} ${pad('max', 7)}`, 'head');
  for (const d of rows) {
    const label = '  '.repeat(d.depth || 0) + (d.dll ? '[dll] ' : '') + d.name;
    const pct = Number(d.pct) || 0;
    // A summary row (between steps / small steps), so the children add up to their parent.
    if (d.note) {
      luaLine(host, `${label.padEnd(34)} ${pad(f(pct, 1) + '%', 7)} ${pad(f(d.msFrame, 3), 9)}`, 'dim');
      // What a small-steps row folded, costliest first: together they can be half the parent.
      const items = Array.isArray(d.items) ? d.items : [];
      const indent = '  '.repeat((d.depth || 0) + 1);
      for (const it of items.slice(0, SMALL_LISTED)) {
        luaLine(host, `${(indent + '· ' + it.name).padEnd(34)} ${pad('', 7)} ${pad(f(it.msFrame, 3), 9)}`, 'dim');
      }
      if (items.length > SMALL_LISTED) {
        luaLine(host, `${indent}  … ${items.length - SMALL_LISTED} more`, 'dim');
      }
      continue;
    }
    luaLine(host, `${label.padEnd(34)} ${pad(f(pct, 1) + '%', 7)} ${pad(f(d.msFrame, 3), 9)} `
                + `${pad(f(d.selfMs, 3), 8)} ${pad(f(d.callsPerFrame, 2), 8)} ${pad(f(d.msCall, 3), 8)} `
                + `${pad(d.maxMs == null ? '-' : f(d.maxMs, 2), 7)}`,
            pct >= RED_PCT ? 'red' : pct >= AMBER_PCT ? 'amber' : '');
  }
  if (lua.hidden > 0) luaLine(host, `+${lua.hidden} rows under ${f(lua.floorMs, 2)} ms/frame`, 'dim');
  luaLine(host, 'an indented row is inside the one above it; a [dll] row breaks down its parent, '
              + 'it does not add to it', 'dim');
}

// ---- the frame trace ---------------------------------------------------------------------------
//
// The ring as a polyline over its own axis (mean + 2 sigma, smoothed by the DLL), dashed lines at 16.7
// and 33.3 ms, and a tick per mark with its name on hover. frame-trace.md §6.
const TRACE_W = 600, TRACE_H = 120, TRACE_PAD = 4;
const SVG_NS = 'http://www.w3.org/2000/svg';

function svgEl(tag, attrs) {
  const el = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs || {})) el.setAttribute(k, String(v));
  return el;
}

export function drawTrace(frame, host, ageMs) {
  host.textContent = '';
  if (!frame || !Array.isArray(frame.trace) || frame.trace.length === 0) {
    const n = document.createElement('div');
    n.className = 'note';
    n.textContent = frame === undefined ? 'frame trace: this DLL does not publish one'
                                        : 'frame trace: nothing published yet -- needs a session running';
    host.append(n);
    return;
  }
  const trace = frame.trace.map((us) => (Number(us) || 0) / 1000);
  const top = Math.max(Number(frame.scaleMax) || 0, 2);
  const x = (i) => TRACE_PAD + (i / Math.max(trace.length - 1, 1)) * (TRACE_W - 2 * TRACE_PAD);
  const y = (ms) => TRACE_PAD + (1 - Math.min(ms / top, 1)) * (TRACE_H - 2 * TRACE_PAD);
  const svg = svgEl('svg', { viewBox: `0 0 ${TRACE_W} ${TRACE_H}`, preserveAspectRatio: 'none' });
  for (const ref of [16.7, 33.3]) {
    if (ref > top) continue;
    svg.append(svgEl('line', { x1: TRACE_PAD, x2: TRACE_W - TRACE_PAD, y1: y(ref), y2: y(ref),
                               class: 'ref', 'stroke-dasharray': '4 4' }));
  }
  svg.append(svgEl('polyline', { class: 'trace-line', fill: 'none',
                                 points: trace.map((ms, i) => `${x(i).toFixed(1)},${y(ms).toFixed(1)}`).join(' ') }));
  // Our share of each frame, on the same axis (frame-trace.md §3): absent from an older DLL.
  const ours = Array.isArray(frame.ours) && frame.ours.length === trace.length
    ? frame.ours.map((us) => (Number(us) || 0) / 1000) : null;
  if (ours) {
    svg.append(svgEl('polyline', { class: 'ours-line', fill: 'none',
                                   points: ours.map((ms, i) => `${x(i).toFixed(1)},${y(ms).toFixed(1)}`).join(' ') }));
  }
  const first = Number(frame.first) || 0;
  for (const m of frame.marks || []) {
    const i = (Number(m.frame) - first) & 0xFFFFFF;
    if (i < 0 || i >= trace.length) continue;
    const tick = svgEl('line', { x1: x(i), x2: x(i), y1: TRACE_PAD, y2: TRACE_H - TRACE_PAD,
                                 class: 'mark mark-' + (m.kind || 'event') });
    const title = svgEl('title', {});
    title.textContent = `${m.name || m.kind} @ frame ${m.frame}  (${trace[i].toFixed(1)} ms)`;
    tick.append(title);
    svg.append(tick);
  }
  host.append(svg);
  const n = document.createElement('div');
  n.className = 'note';
  const f = (v, d) => (Number(v) || 0).toFixed(d);
  const mean = Number(frame.mean) || 0;
  const oursNote = ours ? `  NightCityNet ${f(frame.oursMean, 2)} ms = ${f(mean > 0 ? 100 * (Number(frame.oursMean) || 0) / mean : 0, 1)}%`
                        : '';
  // A shut gate leaves the last publish standing, so an old ring says so, like the Lua table's push age.
  const stale = Number(ageMs) > 3000 ? `  (last publish ${f(ageMs / 1000, 0)}s ago — loading or paused)` : '';
  n.textContent = `${trace.length} frames  mean ${f(frame.mean, 2)} ms  sigma ${f(frame.sigma, 2)}  `
                + `p95 ${f(frame.p95, 1)}  p99 ${f(frame.p99, 1)}${oursNote}  over 33: ${frame.over33 || 0}  `
                + `over 100: ${frame.over100 || 0}  axis ${f(top, 1)} ms  marks ${(frame.marks || []).length}${stale}`;
  host.append(n);
}

// Armed-but-idle and off are the same empty tree, so `recording` comes from the reply.
function renderPerf(reply) {
  renderLua(reply && reply.lua, Number(reply && reply.luaAgeMs));
  drawTrace(reply ? reply.frame : undefined, $('perf-trace'), Number(reply && reply.frameAgeMs));
  drawMemory(reply ? reply.memory : undefined, $('perf-mem-status'), $('perf-mem-chart'));
  drawCapture(reply ? reply.spikes : undefined, $('perf-capture'));
  P.strip = !!(reply && reply.strip);
  $('perf-strip').textContent = P.strip ? 'Strip on' : 'Strip';
  const flame = $('perf-flame');
  const rows  = $('perf-rows');
  flame.textContent = '';
  rows.textContent  = '';
  const recording = !!(reply && reply.recording);
  const tree = (reply && reply.tree) || null;
  P.recording = recording;
  // The button is the ACTION it will take, not the state: "Stop" while recording.
  $('perf-record').textContent = recording ? 'Stop' : 'Record';

  if (!tree || !tree.name) {
    $('perf-note').textContent = recording
      ? 'recording — nothing has run yet'
      : 'not recording — press Record';
    return;
  }
  const rootUs = Number(tree.totalUs) || 0;
  $('perf-note').textContent = perfHeadline(tree) + (recording ? '' : ' (stopped)');
  drawFlame(tree, rootUs, flame);

  // The same tree, self-time descending: the flame shows nesting, this shows what is expensive.
  const flat = [];
  (function walk(n, depth) {
    if (!n || typeof n !== 'object') return;
    flat.push({ name: n.name, depth, calls: Number(n.calls) || 0,
                total: Number(n.totalUs) || 0, self: Number(n.selfUs) || 0,
                p95: n.p95Us, p99: n.p99Us, max: n.maxUs });
    for (const k of n.children || []) walk(k, depth + 1);
  })(tree, 0);
  flat.sort((a, b) => b.self - a.self);
  for (const r of flat) {
    const el = document.createElement('div');
    el.className = 'perf-row';
    const per = r.calls > 0 ? (r.total / r.calls / 1000) : 0;
    // p95/p99 over the last 300 calls, under the max: a dash from a DLL that does not carry them.
    const ms = (us) => (us === undefined || us === null ? '-' : (Number(us) / 1000).toFixed(3));
    el.textContent = `${r.name}  ${r.calls} calls  `
                   + `${(r.total / 1000).toFixed(3)} ms total  `
                   + `${(r.self / 1000).toFixed(3)} ms self  ${per.toFixed(3)} ms/call  `
                   + `p95 ${ms(r.p95)}  p99 ${ms(r.p99)}  max ${ms(r.max)}`;
    rows.append(el);
  }
}

const P = { recording: false, strip: false };

export async function loadPerf() {
  try {
    renderPerf(await getJSON('/api/perf'));
  } catch (e) {
    $('perf-note').textContent = 'could not read /api/perf: ' + e;
  }
}

// The game thread applies this at its next publish, so re-read rather than trusting the reply.
async function perfSet(on, reset) {
  try {
    await postJSON('/api/perf', { on, reset });
  } catch (e) {
    $('perf-note').textContent = 'could not set /api/perf: ' + e;
    return;
  }
  await new Promise((r) => setTimeout(r, 600));
  await loadPerf();
}

// The in-game strip alone: {strip} leaves the recorder where it is.
async function perfStrip(on) {
  try {
    await postJSON('/api/perf', { strip: on });
  } catch (e) {
    $('perf-note').textContent = 'could not set /api/perf: ' + e;
    return;
  }
  await loadPerf();
}

// Save: the DLL packs this pane's answer, the machine and the logs as one zip, keys masked, and the browser
// downloads it. The note carries the DLL's counts, or its reason for refusing.
export async function savePerf() {
  const btn  = $('perf-save');
  const note = $('perf-save-note');
  btn.disabled = true;
  note.textContent = 'saving…';
  try {
    const r = await postBlob('/api/perf/save', {});
    if (r.ok) {
      saveFile(r.blob, r.name || 'NightCityNet-Perf.zip');
      const info = r.info || {};
      note.textContent = `saved ${r.name}: ${info.files || 0} files, ${(r.blob.size / 1024).toFixed(0)} KB, `
                       + `${info.maskedValues || 0} secret value(s) masked`;
    } else {
      note.textContent = 'save refused: ' + ((r.info && r.info.why) || ('HTTP ' + r.status));
    }
  } catch (e) {
    note.textContent = 'could not reach the mod: ' + e.message;
  } finally {
    btn.disabled = false;
  }
}

// ---- threads -----------------------------------------------------------------------------------
//
// cpu% is measured between two reads, so the first one after load shows '-' until refresh.
function pct(v) { return v < 0 ? '    -' : v.toFixed(1).padStart(5) + '%'; }

function thrRow(host, text) {
  const el = document.createElement('div');
  el.className = 'perf-row';
  el.textContent = text;
  host.append(el);
}

export async function loadThreads() {
  let r;
  try {
    r = await getJSON('/api/threads');
  } catch (e) {
    $('thr-note').textContent = 'could not read /api/threads: ' + e;
    return;
  }
  const mods = $('thr-mods');
  const rows = $('thr-rows');
  mods.textContent = '';
  rows.textContent = '';
  if (!r || !r.ok) {
    $('thr-note').textContent = (r && r.error) || 'no answer';
    return;
  }
  const grew = r.total - r.totalAtFirstLook;
  $('thr-note').textContent = `${r.total} threads · ${grew >= 0 ? '+' : ''}${grew} since DLL load`
                            + (r.unreadable ? ` · ${r.unreadable} unreadable` : '');
  for (const m of r.byModule) {
    const d = m.sinceFirstLook;
    thrRow(mods, `${String(m.count).padStart(4)}  ${(d > 0 ? '+' + d : String(d)).padStart(5)}  `
               + `${pct(m.cpuPct)}  ${m.module}${m.module === r.self ? '  (ours)' : ''}`);
  }
  thrRow(rows, '');
  const list = [...r.threads].sort((a, b) => (b.cpuPct - a.cpuPct) || (b.cpuMs - a.cpuMs));
  for (const t of list) {
    thrRow(rows, `${String(t.tid).padStart(6)}  ${pct(t.cpuPct)}  `
               + `${(t.cpuMs / 1000).toFixed(1).padStart(8)}s cpu  `
               + `${Math.round(t.ageS).toString().padStart(6)}s old  ${t.start}`
               + (t.name ? `  "${t.name}"` : ''));
  }
}

export function wire() {
  buildStrip();
  $('thr-refresh').onclick = () => loadThreads();
  wireReport();
  // buildStrip only lights a button; without this both panes render stacked until somebody clicks.
  setPane(PANES[0].key);
  $('perf-record').onclick  = () => perfSet(!P.recording, false);
  // Clear without changing the switch: a run you want to start clean from where you are standing.
  $('perf-clear').onclick   = () => perfSet(P.recording, true);
  $('perf-strip').onclick   = () => perfStrip(!P.strip);
  $('perf-save').onclick    = () => savePerf();
  $('db-refresh').onclick = () => loadStores();
  $('gr-reload').onclick  = () => loadGraphOwners();
  $('gr-who').onchange    = () => { G.who = $('gr-who').value; loadGraphFacts(); };
  // A TABLE CHANGE RESETS THE NPC FILTER TOO. The selection belongs to the table it was chosen in:
  // the tables hold wildly different id sets (measured: memories 3, characters 49, persisted_npcs
  // 323), so carrying it over asks the new table about somebody it has never heard of and shows an
  // empty page before the picker refills itself from the reply.
  $('mem-table').onchange = () => {
    M.table  = $('mem-table').value;
    M.offset = 0;
    M.who    = '';
    loadMemoryRows();
  };
  $('mem-who').onchange   = () => { M.who   = $('mem-who').value;   M.offset = 0; loadMemoryRows(); };
  $('mem-prev').onclick   = () => { M.offset = Math.max(0, M.offset - M.limit); loadMemoryRows(); };
  // BOUNDED BY THE TOTAL. Unbounded, `next` walked past the end and the range line inverted --
  // "101–100 of 56", an end before its start -- and every click was another round trip to walk back.
  $('mem-next').onclick   = () => {
    if (M.total != null && M.offset + M.limit >= M.total) return;
    M.offset += M.limit;
    loadMemoryRows();
  };
  $('mem-run').onclick    = () => runQuery();
  // Ctrl/Cmd+Enter runs it; a bare Enter is a newline, because this is a multi-line editor and a
  // query you cannot break across lines is a query you stop writing.
  $('mem-sql').onkeydown  = (e) => { if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) runQuery(); };
  $('vec-run').onclick    = () => runExplain();
  // CHANGING WHO INVALIDATES THE ANSWER ON SCREEN. Assigning V.who alone left the previous NPC's
  // hits under the new NPC's name -- and no race was needed: an in-flight reply still matched
  // V.seq, so it painted anyway. Bump the token and clear, exactly as the graph picker does.
  $('vec-who').onchange   = () => { V.who = $('vec-who').value; clearExplain(); };
  // Enter runs it. This is a query box; reaching for the mouse to ask the next phrasing is the
  // difference between probing a ranking and giving up on it.
  $('vec-q').onkeydown    = (e) => { if (e.key === 'Enter') runExplain(); };
}

const D = { data: null, selected: null };

export async function loadStores() {
  // An empty store list and a failed fetch must not look identical.
  try {
    D.data = await getJSON('api/stores');
  } catch (e) {
    const host = $('db-rows');
    if (host) {
      host.textContent = '';
      const t = document.createElement('div');
      t.className = 'txt';
      t.textContent = 'Could not read the stores: ' + String((e && e.message) || e);
      host.append(t);
    }
    return;
  }
  if (!D.selected && D.data.stores && D.data.stores.length) D.selected = D.data.stores[0].id;
  renderList();
  renderSelected();
}

function fmtBytes(n) {
  if (n == null || n < 0) return '';
  if (n < 1024) return n + ' B';
  if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' KB';
  return (n / 1024 / 1024).toFixed(1) + ' MB';
}

function current() {
  return (D.data && D.data.stores || []).find((s) => s.id === D.selected) || null;
}

function renderList() {
  const stores = (D.data && D.data.stores) || [];
  $('db-count').textContent = String(stores.length);
  $('db-dir').textContent = (D.data && D.data.dataDir) || '';

  const host = $('db-rows');
  host.textContent = '';
  for (const s of stores) {
    const row = document.createElement('div');
    row.className = 'near-row' + (s.id === D.selected ? ' on' : '');
    const dot = document.createElement('span');
    dot.className = 'db-dot' + (s.ok ? ' on' : '');
    const who = document.createElement('div');
    who.className = 'who';
    const nm = document.createElement('div'); nm.className = 'nm'; nm.textContent = s.id;
    const rl = document.createElement('div'); rl.className = 'rl'; rl.textContent = s.what || '';
    who.append(nm, rl);
    const b = document.createElement('span');
    b.className = 'd'; b.textContent = fmtBytes(s.bytes);
    row.append(dot, who, b);
    row.onclick = () => { D.selected = s.id; renderList(); renderSelected(); };
    host.append(row);
  }
}

function renderSelected() {
  const s = current();
  $('db-title').textContent = s ? s.id : 'SELECT A STORE';
  $('db-bytes').textContent = s ? fmtBytes(s.bytes) : '';

  const st = $('db-status');
  st.textContent = '';
  if (!s) return;

  const what = document.createElement('p');
  what.className = 'db-what';
  what.textContent = s.what || '';
  st.append(what);

  const d = s.detail || {};
  const rows = [];
  for (const [k, v] of Object.entries(d)) {
    if (k === 'tables' || k === 'note' || k === 'absent') continue;
    // A nested value (the memory row's `migration`) is one line of JSON; String() says [object Object].
    rows.push([k, v !== null && typeof v === 'object' ? JSON.stringify(v) : String(v)]);
  }
  for (const [k, v] of Object.entries(d.tables || {})) rows.push([k, String(v)]);
  rows.sort((a, b) => a[0].localeCompare(b[0]));

  const kv = document.createElement('dl');
  kv.className = 'kv';
  for (const [k, v] of rows) {
    const dt = document.createElement('dt'); dt.textContent = k;
    const dd = document.createElement('dd'); dd.textContent = v;
    // A zero is what "silently stopped" looks like, so it is dimmed rather than given the same
    // weight as a real count.
    if (v === '0' || v === 'false') dd.classList.add('zero');
    kv.append(dt, dd);
  }
  st.append(kv);

  for (const key of ['note', 'absent']) {
    if (!d[key]) continue;
    const p = document.createElement('p');
    p.className = 'db-note' + (key === 'absent' ? ' bad' : '');
    p.textContent = d[key];
    st.append(p);
  }
  if (s.path) {
    const p = document.createElement('p');
    p.className = 'db-path'; p.textContent = s.path;
    st.append(p);
  }

  renderCrud(s);
}

// WHAT EACH STORE WILL LET YOU DO, and -- for now -- what it will not.
//
// Reads are safe from this thread; WRITES are the open question. SqliteMemoryStore is internally
// mutexed, so a write here would not corrupt anything, but a Brain worker may be mid-turn using the
// row being deleted: not a crash, a gameplay surprise. The alternative is routing writes through the
// game thread the way the config editor does. Until that is decided this pane states the position
// rather than shipping a button whose consequences nobody chose.
const CRUD = {
  // The memory DB browses for real (the mem-* block). Writes stay unwired -- see the note below,
  // which is a decision that has not changed.
  memory: { reads: [],
            writes: 'delete a memory, edit a persona',
            api: null },
  // The graph browses for real (the gr-* block below); `reads` is empty so the disabled-chip
  // placeholder does not render underneath a working control.
  graph:  { reads: [],
            writes: 'delete a fact (GraphFactStore::Delete already exists)',
            api: null },
  // The vector store browses too (the vec-* block); nothing to write, as before.
  vector: { reads: [], writes: 'nothing to write -- rebuilt per query', api: null },
  poi:    { reads: ['pois by kind, by radius'], writes: 'read-only: an offline bake', api: null },
  region: { reads: ['region boxes'], writes: 'read-only: an offline bake', api: null },
};

function renderCrud(s) {
  const host = $('db-crud');
  host.textContent = '';

  // The graph is the one store you cannot understand from a count. "entities: 14" says the mirror is
  // running and nothing about WHAT anyone believes, which is the only question anybody opens this
  // tab with. So it gets a real browser instead of the placeholder chips.
  const isGraph  = s.id === 'graph';
  const isVector = s.id === 'vector';
  const isMemory = s.id === 'memory';
  $('gr-wrap').hidden  = !isGraph;
  $('vec-wrap').hidden = !isVector;
  $('mem-wrap').hidden = !isMemory;
  if (isMemory) {
    $('db-crud-note').textContent = '';
    // A RESULT IS A MOMENT, NOT A VIEW. The browser above refreshes on every entry; leaving the old
    // query grid beside it would show an arbitrarily old answer next to current rows, with nothing
    // saying which is which.
    Q.seq++;
    $('mem-sql-rows').textContent = '';
    memSqlNote('', false);
    loadMemoryTables();
    return;
  }
  if (isGraph) {
    $('db-crud-note').textContent = '';
    loadGraphOwners();
    return;
  }
  if (isVector) {
    $('db-crud-note').textContent = '';
    loadVector();
    return;
  }

  const spec = CRUD[s.id] || { reads: [], writes: '' };
  $('db-crud-note').textContent = spec.api ? '' : 'not wired yet';

  if (spec.reads.length) {
    const h = document.createElement('h3');
    h.textContent = 'browse';
    const chips = document.createElement('div');
    chips.className = 'chips';
    for (const r of spec.reads) {
      const b = document.createElement('button');
      b.type = 'button';
      b.textContent = r;
      b.disabled = !spec.api;      // enabled per store as its endpoint lands
      chips.append(b);
    }
    host.append(h, chips);
  }

  const h2 = document.createElement('h3');
  h2.textContent = 'writes';
  const p = document.createElement('p');
  p.className = 'db-note';
  p.textContent = spec.writes || '—';
  host.append(h2, p);

  if (!spec.api) {
    const why = document.createElement('p');
    why.className = 'db-path';
    why.textContent =
      'Reads are safe from the HTTP thread. Writes are not yet wired: the store is mutexed, but a '
      + 'Brain worker may be mid-turn on the row you delete. Routing writes through the game thread '
      + '(as the Settings tab does) is the safe alternative and is the decision still open.';
    host.append(why);
  }
}

// ---------------------------------------------------------------------------
// the graph browser: pick an owner, see what they believe
// ---------------------------------------------------------------------------

// Owner selection survives a reload, so the picker does not throw you back to "all" every time.
// `seq` stamps each facts request: the pane is re-entered on every tab entry, store click and
// refresh, so two loads overlap routinely and only the newest may paint.
const G = { owners: null, who: '*', seq: 0 };

// The graph keys people on their EID, and the panel's recurring bug is mistaking one id for another
// person -- so where a display name is known, show BOTH. `name:henry sanchez` next to "Henry
// Sanchez" is the difference between a mention and somebody with a real id.
function ownerLabel(npcId) {
  const ents = (G.owners && Array.isArray(G.owners.entities)) ? G.owners.entities : [];
  const hit = ents.find((e) => e && e.id === npcId);
  return (hit && hit.name && hit.name !== npcId) ? `${hit.name} · ${npcId}` : npcId;
}

function fillOwners() {
  const sel = $('gr-who');
  if (!sel) return;
  // Built BEFORE the select is cleared: a malformed payload used to throw halfway through and leave
  // the picker with zero options -- not even "all" -- which the reload button could not recover.
  const owners = (G.owners && Array.isArray(G.owners.owners)) ? G.owners.owners : [];
  const total = owners.reduce((n, o) => n + ((o && o.facts) || 0), 0);

  const opts = [];
  const all = document.createElement('option');
  all.value = '*';
  all.textContent = `all owners (${owners.length}) — ${total} facts`;
  opts.push(all);

  for (const o of owners) {
    const opt = document.createElement('option');
    opt.value = o.npcId;
    opt.textContent = `${ownerLabel(o.npcId)} — ${o.facts}`;
    opts.push(opt);
  }
  sel.textContent = '';
  sel.append(...opts);

  // An owner that vanished between reloads must not leave the picker showing a selection it no
  // longer has; fall back to "all" rather than silently querying a stale id.
  if (G.who !== '*' && !owners.some((o) => o && o.npcId === G.who)) G.who = '*';
  sel.value = G.who;
}

async function loadGraphOwners() {
  try { G.owners = await getJSON('api/graph/owners'); }
  catch (e) { setGraphNote('could not read the graph: ' + e.message, true); return; }
  fillOwners();

  // THE SERVER'S NOTE IS THE ANSWER when there is nobody to pick. "extraction has written none" and
  // "no fact has been extracted this save" are different states with the same empty list, and only
  // the DLL can tell them apart -- discarding it is how this store's absence reads as a quiet day.
  const owners = (G.owners && Array.isArray(G.owners.owners)) ? G.owners.owners : [];
  if (!owners.length && G.owners && G.owners.note) {
    $('gr-facts').textContent = '';
    setGraphNote(G.owners.note, true);
    return;
  }
  loadGraphFacts();
}

function setGraphNote(text, bad) {
  const n = $('gr-note');
  if (!n) return;
  n.textContent = text || '';
  n.className = bad ? 'gr-note warn' : 'gr-note';
}

// ONE COLUMN LIST, used for both the header and the cells. They were two parallel arrays that drifted
// apart -- the column headed `seen` was showing certainty and lastSeen was never rendered at all,
// even though it is what the table is SORTED by. A shared spec makes that misalignment impossible to
// write, rather than something a test has to notice.
const GR_COLS = [
  { h: 'subject', get: (f) => f.subject },
  { h: 'type',    get: (f) => f.type },
  { h: 'key',     get: (f) => f.key },
  { h: 'value',   get: (f) => f.value },
  { h: 'cert',    get: (f) => f.certainty },
  // The sort key, on screen: a fact's rank comes from how recently and how often it was confirmed,
  // so hiding both leaves the ordering unexplainable.
  { h: 'seen',    get: (f) => f.lastSeen },
  // Strength is a COUNT, and 0 is a real answer -- `|| 1` used to print it as 1.
  { h: 'x',       get: (f) => f.strength },
];

async function loadGraphFacts() {
  const host = $('gr-facts');
  if (!host) return;

  // `my`/`G.seq` IS THE FIX. Without it a slow reply for one owner renders under the next owner's
  // name -- and since the owner column is dropped in a single-owner view, nothing on screen reveals
  // the mismatch. It fires without fast clicking: renderCrud re-enters on every tab entry, store
  // click and refresh.
  //
  // Capturing `who` is belt-and-braces, not the fix, and a mutation test says so -- with the guard
  // in place, reading G.who after the await behaves identically, because every path that changes
  // the selection starts a new request in the same breath. Keep it anyway: it makes the request
  // that decides the COLUMNS and the request that returns the ROWS visibly the same one.
  const who = G.who;
  const my  = ++G.seq;
  // Cleared before the request, not after it: a failed fetch used to return early and leave the
  // PREVIOUS owner's rows sitting under the new owner's name.
  host.textContent = '';

  let data;
  try { data = await getJSON('api/graph/facts?npcId=' + encodeURIComponent(who)); }
  catch (e) {
    if (my === G.seq) setGraphNote('could not read the facts: ' + e.message, true);
    return;
  }
  if (my !== G.seq) return;   // a newer selection has already answered; this reply is stale

  // A MISSING `facts` IS NOT AN EMPTY ONE. Both render no rows, but one means this owner holds
  // nothing and the other means the reply was not the shape we asked for -- an older DLL, a renamed
  // field. Reporting the second as a tidy "0 facts" is how a broken endpoint passes for a quiet day,
  // which is the failure this whole pane exists to make impossible.
  const malformed = !Array.isArray(data.facts);
  const facts = malformed ? [] : data.facts;

  // The server's own note explains an empty table -- "nobody owns a fact yet" is a different state
  // from "this id owns none", and only the server can tell them apart. Shown WITH the count, not
  // instead of it, so a note that arrives alongside rows does not hide how many there are.
  const count = `${facts.length} fact${facts.length === 1 ? '' : 's'}`;
  const note = malformed ? 'the reply carried no facts list' : data.note;
  setGraphNote(note ? `${count} — ${note}` : count, !!note);
  if (!facts.length) return;

  // Newest-confirmed first: what an NPC just learned is what you are here to check.
  facts.sort((a, b) => (b.lastSeen || 0) - (a.lastSeen || 0));

  // `owner` only earns its column when several owners are on screen at once. It stays the raw npcId
  // even though a display name may be known: this column is the JOIN KEY you would grep the log for.
  const cols = (who === '*' ? [{ h: 'owner', get: (f) => f.npcId }] : []).concat(GR_COLS);

  const t = document.createElement('table');
  t.className = 'gr-table';
  const head = document.createElement('tr');
  for (const c of cols) {
    const th = document.createElement('th');
    th.textContent = c.h;
    head.append(th);
  }
  t.append(head);

  for (const f of facts) {
    const tr = document.createElement('tr');
    for (const c of cols) {
      const v = c.get(f);
      const td = document.createElement('td');
      td.textContent = v == null ? '' : String(v);   // textContent: all of this is model output
      tr.append(td);
    }
    // An implied fact is a guess the model made; it should not read with the same weight as
    // something the NPC was told outright.
    if (f.certainty === 'implied') tr.className = 'gr-implied';
    t.append(tr);
  }
  host.append(t);
}

// ---------------------------------------------------------------------------
// the memory pane: the rows themselves
// ---------------------------------------------------------------------------

const M = { index: null, table: '', who: '', offset: 0, limit: 100, seq: 0, total: null };

// The note carries failures as well as counts, so it needs the same flagged/unflagged distinction
// the graph pane has -- a dead DLL reported in the dim styling of a normal count reads as data.
function memNote(text, bad) {
  const n = $('mem-note');
  if (!n) return;
  n.textContent = text || '';
  n.className = bad ? 'gr-note warn' : 'gr-note';
}

function fillMemoryPickers() {
  const idx = M.index || {};
  const tables = (Array.isArray(idx.tables) ? idx.tables : []).filter(Boolean);
  const owners = (Array.isArray(idx.owners) ? idx.owners : []).filter(Boolean);

  const tSel = $('mem-table');
  const tOpts = [];
  for (const t of tables) {
    const o = document.createElement('option');
    o.value = t.name;
    // A null count means the table exists in the schema but Stats() does not know it -- worth
    // seeing rather than smoothing over, since that gap is how a renamed table goes unnoticed.
    o.textContent = `${t.name} — ${t.rows == null ? '?' : t.rows}`;
    tOpts.push(o);
  }
  if (!tables.some((t) => t.name === M.table)) M.table = tables.length ? tables[0].name : '';
  tSel.textContent = '';
  tSel.append(...tOpts);
  tSel.value = M.table;

  fillMemoryOwners(owners, 'memories');
}

// THE PICKER BELONGS TO THE TABLE ON SCREEN, not to `memories`. The tables disagree wildly about
// who is in them -- measured on a real save, memories had 3 distinct npcIds while characters had 49
// and persisted_npcs 323 -- so a picker built once from the index offered three ids that need not
// appear in the table you are looking at. Refilled from every rows reply.
function fillMemoryOwners(owners, countKey) {
  const wSel = $('mem-who');
  if (!wSel) return;
  const list = (Array.isArray(owners) ? owners : []).filter(Boolean);
  const opts = [];
  const all = document.createElement('option');
  all.value = '';
  all.textContent = `every NPC (${list.length})`;
  opts.push(all);
  for (const o of list) {
    const opt = document.createElement('option');
    opt.value = o.npcId;
    opt.textContent = `${o.npcId} — ${o[countKey] ?? o.rows ?? o.memories ?? '?'}`;
    opts.push(opt);
  }
  // An id that is not in THIS table cannot filter it, so carrying the selection over from the last
  // table would silently show an empty page under a name the table has never heard of.
  if (M.who && !list.some((o) => o.npcId === M.who)) M.who = '';
  wSel.textContent = '';
  wSel.append(...opts);
  wSel.value = M.who;
}

export async function loadMemoryTables() {
  const my = ++M.seq;
  try { M.index = await getJSON('api/memory/tables'); }
  catch (e) {
    if (my !== M.seq) return;
    M.index = null;
    $('mem-rows').textContent = '';
    memNote('could not read the database: ' + e.message, true);
    return;
  }
  if (my !== M.seq) return;
  fillMemoryPickers();
  loadMemoryRows();
}

async function loadMemoryRows() {
  const host = $('mem-rows');
  const my = ++M.seq;
  host.textContent = '';
  if (!M.table) { memNote('no tables', true); return; }

  let data;
  const q = `api/memory/rows?table=${encodeURIComponent(M.table)}`
          + `&npcId=${encodeURIComponent(M.who)}&limit=${M.limit}&offset=${M.offset}`;
  try { data = await getJSON(q); }
  catch (e) {
    if (my === M.seq) memNote('could not read the rows: ' + e.message, true);
    return;
  }
  if (my !== M.seq) return;

  // The picker follows the table. Refilled BEFORE the note is written, because dropping a selection
  // the new table cannot honour changes what the note should say about filtering.
  if (data.owners !== undefined) fillMemoryOwners(data.owners, 'rows');

  const cols = Array.isArray(data.columns) ? data.columns : [];
  const rows = (Array.isArray(data.rows) ? data.rows : []).filter(Array.isArray);
  // A total the server did not send is not zero. `0–2 of 0` under two visible rows is the same
  // reassuring-absence lie the vector pane's `num` was written against.
  const known = Number.isFinite(Number(data.total)) && data.total != null;
  M.total = known ? Number(data.total) : null;

  // NO RANGE WHEN THERE IS NOTHING IN IT. `101–100` -- an end before its start -- is what an
  // unbounded `next` used to produce, and it reads as a rendering bug rather than as "past the end".
  let note = rows.length
    ? `${M.offset + 1}–${M.offset + rows.length} of ${known ? M.total : '—'}`
    : `0 of ${known ? M.total : '—'}`;

  // NOT EVERY TABLE IS PER-NPC. affect and familiarity key on (subject, object), so the picker
  // above cannot filter them -- and saying nothing would present every pair in the save as this
  // one NPC's feelings.
  //
  // `!== true`, NOT `=== false`: a reply that OMITS the field must not take the reassuring branch.
  // Only the affirmative licenses silence.
  const unfiltered = M.who && data.npcScoped !== true;
  if (unfiltered) note += `  ·  NOT filtered: ${M.table} has no npc_id`;
  if (data.note) note += `  ·  ${data.note}`;
  memNote(note, !!data.note || unfiltered);
  renderGrid(host, cols, rows, 'mem-table');
  if (M.table === PERSONS_TABLE) addPersonActions(host, cols, rows, () => loadMemoryRows());
}

// THE ONE result grid, used by the browser AND the query box -- and it has to stay the one, not two
// copies with a comment claiming otherwise. GR_COLS above records what a second copy costs in this
// exact file: a header and its cells drifted apart and the mismatch shipped. Every rule that keeps
// them honest lives here once.
function renderGrid(host, cols, rows, extraClass) {
  host.textContent = '';
  if (!cols.length || !rows.length) return;
  const t = document.createElement('table');
  t.className = 'gr-table ' + extraClass;
  const head = document.createElement('tr');
  for (const c of cols) {
    const th = document.createElement('th');
    th.textContent = c;
    head.append(th);
  }
  t.append(head);
  for (const r of rows) {
    const tr = document.createElement('tr');
    for (let i = 0; i < cols.length; i++) {
      const td = document.createElement('td');
      const isNull = r[i] === null;
      const missing = i >= r.length;
      const cell = document.createElement('span');
      cell.className = 'mem-cell';
      cell.textContent = isNull ? 'NULL' : (missing ? '' : String(r[i]));   // textContent: DB content
      if (isNull) td.className = 'mem-null';
      else if (missing) td.className = 'mem-missing';
      td.append(cell);
      tr.append(td);
    }
    t.append(tr);
  }
  host.append(t);
}

// ITS OWN TOKEN, NOT M.seq. Sharing the browser's meant the two panes cancelled each other: a table
// click discarded an in-flight query's answer and stranded the note on "running…", and a `run` click
// blanked the browser permanently by invalidating the row load that had already cleared the table.
// The second is a regression to code that was already shipped. They are independent requests into
// independent slots, so they get independent tokens.
const Q = { seq: 0 };

async function runQuery() {
  const host = $('mem-sql-rows');
  const sql = $('mem-sql').value;
  // GUARD BEFORE THE TOKEN. Bumping first meant a stray click on an empty box cancelled whatever
  // the browser was loading without issuing a single request of its own.
  if (!sql.trim()) { host.textContent = ''; memSqlNote('type a query', true); return; }
  const my = ++Q.seq;
  host.textContent = '';
  memSqlNote('running…', false);

  let data;
  try { data = await postJSON('api/memory/query', { sql, limit: 200 }); }
  catch (e) {
    if (my === Q.seq) memSqlNote('the query could not be sent: ' + e.message, true);
    return;
  }
  if (my !== Q.seq) return;

  // NOT A RESULT SET AT ALL. postJSON returns r.json() without checking r.ok, so a 4xx body, a bare
  // `null` or any JSON scalar arrives here -- and reading .error off null throws inside a
  // fire-and-forget chain, leaving the pane on "running…" forever with only a console line.
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    memSqlNote('the reply was not a result set', true);
    return;
  }
  if (data.error) { memSqlNote(data.error, true); return; }

  // A REPLY WITH NEITHER ROWS NOR AN ERROR IS NOT AN EMPTY RESULT SET. Degrading both to [] reads as
  // "0 rows" -- indistinguishable from a query that legitimately matched nothing. Both sibling panes
  // in this file already refuse that; this was the only reader taking the reassuring branch.
  const malformed = !Array.isArray(data.columns) || !Array.isArray(data.rows);
  const cols = Array.isArray(data.columns) ? data.columns : [];
  const all  = Array.isArray(data.rows) ? data.rows : [];
  const rows = all.filter(Array.isArray);
  let note = `${rows.length} row${rows.length === 1 ? '' : 's'}`;
  if (data.ms != null) note += `  ·  ${data.ms} ms`;
  if (malformed) note += '  ·  the reply carried no result set';
  // Rows dropped for being the wrong shape must be counted out loud, or the total quietly shrinks.
  else if (rows.length !== all.length) note += `  ·  ${all.length - rows.length} malformed row(s) dropped`;
  // A CAP THAT STAYS QUIET READS AS THE WHOLE ANSWER, which is the wrong conclusion to draw from a
  // debug tool -- and the one most likely to be drawn, since the rows look complete.
  if (data.truncated) note += `  ·  CAPPED at ${data.limit ?? rows.length} — there are more`;
  memSqlNote(note, !!data.truncated || malformed || rows.length !== all.length);
  renderGrid(host, cols, rows, 'mem-table');
}

function memSqlNote(text, bad) {
  const n = $('mem-sql-note');
  if (!n) return;
  n.textContent = text || '';
  n.className = bad ? 'gr-note warn' : 'gr-note';
}

// ---------------------------------------------------------------------------
// the vector pane: is the channel covering this save, and why did it return that
// ---------------------------------------------------------------------------

// `seq` for the same reason the graph browser has one -- an explain embeds a query and scores a
// whole pool, so a second run can easily overtake the first.
const V = { status: null, who: '', seq: 0 };

// A NUMBER THE SERVER DID NOT SEND IS NOT ZERO. Every count here fails in the REASSURING direction
// when defaulted -- "no vector: 0", "STALE TAG: 0" read as a healthy store when the truth is that
// nothing was reported at all. In the one pane whose thesis is that absence must not look like a
// quiet day, that is the worst possible default.
const num = (v) => (Number.isFinite(Number(v)) && v != null ? String(Number(v)) : '—');
// The same, for the display of a score: NaN and a silent 0.000 are both lies about a missing field.
const fixed = (v, d) => (Number.isFinite(Number(v)) && v != null ? Number(v).toFixed(d) : '—');

// Coverage is a denominator question. "54 embedded" means nothing without the total, and the two
// failure states below it are different problems with different repairs.
const VEC_ROWS = [
  ['embedder', (s) => s.tag || '— none: recall is lexical only'],
  ['dims',     (s) => num(s.dims)],
  ['floor',    (s) => fixed(s.floor, 2)],
  ['memories', (s) => num(s.rows)],
  // BOTH OF THESE ARE DEFINED RELATIVE TO THE CURRENT MODEL, so with no channel they are zero by
  // definition rather than by measurement -- and "0 / 56" would read as a total embedding failure
  // when the truth is that there is no embedder to have failed.
  ['embedded', (s) => (s.channel === false ? '— channel off' : `${num(s.embedded)} / ${num(s.rows)}`)],
  ['no vector', (s) => num(s.missing)],
  ['STALE TAG', (s) => (s.channel === false ? '— channel off' : num(s.stale))],
];

function renderCoverage() {
  const s = V.status || {};
  const kv = $('vec-cover');
  kv.textContent = '';
  for (const [label, get] of VEC_ROWS) {
    const dt = document.createElement('dt'); dt.textContent = label;
    const dd = document.createElement('dd'); dd.textContent = get(s);
    // A stale row is the one that costs recall silently, so it is the one that gets shouted at --
    // and a zero there is GOOD, unlike the dimmed zeros elsewhere in this tab. But only when there
    // IS a channel: a red alarm beside a note saying "this is a supported install" is worse than no
    // alarm, and the panel has the flag to tell the difference.
    if (label === 'STALE TAG' && s.channel !== false && (s.stale ?? 0) > 0) dd.classList.add('bad');
    kv.append(dt, dd);
  }
  $('vec-note').textContent = s.note || '';
  $('vec-note').className = 'db-note' + (s.channel !== false && s.stale > 0 ? ' bad' : '');

  const sel = $('vec-who');
  const owners = (Array.isArray(s.owners) ? s.owners : []).filter(Boolean);
  // Built before the select is cleared: a null entry used to throw halfway through, leaving the
  // PREVIOUS save's owner list beside the new save's numbers.
  const opts = [];
  for (const o of owners) {
    const opt = document.createElement('option');
    opt.value = o.npcId;
    opt.textContent = `${o.npcId} — ${o.memories}`;
    opts.push(opt);
  }
  const had = V.who;
  if (!owners.some((o) => o.npcId === V.who)) V.who = owners.length ? owners[0].npcId : '';
  sel.textContent = '';
  sel.append(...opts);
  sel.value = V.who;
  // A refresh that MOVED the selection has invalidated whatever is on screen just as surely as a
  // click would have.
  if (had !== V.who) clearExplain();
}

// Whatever is in the hits table belongs to a particular NPC and query; the moment either changes,
// it is somebody else's answer. Bumping seq also discards any reply still in flight.
function clearExplain() {
  V.seq++;
  $('vec-hits').textContent = '';
  $('vec-status').textContent = '';
}

export async function loadVector() {
  const my = ++V.seq;
  try { V.status = await getJSON('api/vector'); }
  catch (e) {
    if (my !== V.seq) return;
    // Do NOT leave the last good read on screen labelled as current -- a dead DLL would still show
    // "embedded 54 / 56, STALE TAG 0" with the error tucked into a 10px span.
    V.status = null;
    renderCoverage();
    $('vec-status').textContent = 'could not read the vector channel: ' + e.message;
    return;
  }
  if (my !== V.seq) return;   // an older read must not paint over a newer one
  renderCoverage();
}

async function runExplain() {
  const host = $('vec-hits');
  const who = V.who;
  const q = $('vec-q').value;
  const my = ++V.seq;
  host.textContent = '';
  if (!who || !q) { $('vec-status').textContent = 'pick an NPC and type a query'; return; }
  $('vec-status').textContent = 'scoring…';

  let data;
  try {
    data = await getJSON(`api/vector/explain?npcId=${encodeURIComponent(who)}&q=${encodeURIComponent(q)}`);
  } catch (e) {
    if (my === V.seq) $('vec-status').textContent = 'explain failed: ' + e.message;
    return;
  }
  if (my !== V.seq) return;

  const hits = (Array.isArray(data.hits) ? data.hits : []).filter(Boolean);
  const taken = hits.filter((h) => h.channel !== 'neither').length;
  // WHAT RECALL WOULD ACTUALLY HAVE INJECTED is the number worth leading with; the rest of the list
  // is there to explain the ones it passed over.
  //
  // WRITTEN EVEN WHEN THERE ARE NO HITS. Skipping it on an empty reply leaves the previous run's
  // line — or a stale "explain failed" — sitting above an empty table, so the server's own "this
  // NPC has no memories to score" would never be seen.
  let status = `${taken} of ${hits.length} would be injected`;
  if (data.floor != null) status += `  ·  floor ${fixed(data.floor, 2)}`;
  // Recency is scored against the caller's clock and a browser has none, so say so rather than
  // letting a column of zeros read as "every memory is ancient".
  if (data.recencyAnchored === false) status += '  ·  recency unanchored (no game clock)';
  if (data.note) status += `  ·  ${data.note}`;
  $('vec-status').textContent = status;
  if (!hits.length) return;

  // Every score goes through `fixed`: an absent field used to render as NaN, and a null one as a
  // confident 0.000 -- the same lie the cosine/measured split exists to prevent, one column over.
  const cols = [
    { h: 'ch',   get: (x) => x.channel },
    { h: 'cos',  get: (x) => (x.measured ? fixed(x.cosine, 3) : '--') },
    { h: 'rel',  get: (x) => fixed(x.relevance, 3) },
    { h: 'ev',   get: (x) => fixed(x.evidence, 2) },
    { h: 'imp',  get: (x) => fixed(x.importance, 2) },
    { h: 'memory', get: (x) => x.text },
  ];

  const t = document.createElement('table');
  t.className = 'gr-table vec-table';
  const head = document.createElement('tr');
  for (const c of cols) {
    const th = document.createElement('th');
    th.textContent = c.h;
    head.append(th);
  }
  t.append(head);

  for (const x of hits) {
    const tr = document.createElement('tr');
    for (const c of cols) {
      const v = c.get(x);
      const td = document.createElement('td');
      td.textContent = v == null ? '' : String(v);   // textContent: memories are model output
      tr.append(td);
    }
    // The three channels read differently on purpose: a vector hit is the interesting one, and a
    // row nothing would take is the answer to "why did she not remember that".
    tr.className = x.channel === 'neither' ? 'gr-implied'
                 : (x.channel === 'vector' ? 'vec-hit' : '');
    t.append(tr);
  }
  host.append(t);
}
