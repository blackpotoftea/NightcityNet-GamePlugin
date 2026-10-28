// perf-memory.js — the Performance Metrics pane's memory section: /api/perf's `memory` as a status line and a chart.
//
// The history is the browser's: one sample per poll while the pane is open, started over after a gap.
'use strict';

const W = 600, H = 120, PAD = 4;
const SVG_NS = 'http://www.w3.org/2000/svg';
// Ten minutes at the pane's 1 s poll.
const KEPT = 600;
// VRAM against the driver's budget: past it the game's textures start moving to system RAM.
const VRAM_NEAR = 0.9;
// A growth rate is judged only over most of its minute; a shorter window is one allocation burst.
const GROWTH_WINDOW_S = 50;
const GROWTH_MB_MIN = 500;
// The poll is 1 s: a longer silence is a gap, a read sooner is an extra one (a button's reload) and is not charted.
const GAP_MS = 5000;
const EXTRA_MS = 500;

const history = [];

function svgEl(tag, attrs) {
  const el = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs || {})) el.setAttribute(k, String(v));
  return el;
}

const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const gb  = (mb) => (mb / 1024).toFixed(1) + ' GB';

// -> { level: 'ok'|'amber'|'red', why: [..] }, worst first.
export function memoryStatus(m) {
  const why = [];
  let level = 'ok';
  const vram = num(m.vramMb), budget = num(m.vramBudgetMb);
  if (vram !== null && budget) {
    const share = vram / budget;
    if (share >= 1)              { level = 'red';   why.push('VRAM over budget'); }
    else if (share >= VRAM_NEAR) { level = 'amber'; why.push('VRAM near budget'); }
  }
  const growth = num(m.growthMbPerMin), window = num(m.growthWindowS);
  if (growth !== null && window !== null && window >= GROWTH_WINDOW_S && growth > GROWTH_MB_MIN) {
    if (level === 'ok') level = 'amber';
    why.push('RAM growing');
  }
  return { level, why };
}

export function memoryLine(m) {
  const parts = [];
  const priv = num(m.privateMb), ws = num(m.workingSetMb);
  if (priv !== null) parts.push(`RAM ${gb(priv)} private` + (ws !== null ? `, ${gb(ws)} resident` : ''));
  const growth = num(m.growthMbPerMin), window = num(m.growthWindowS);
  parts.push(growth === null ? 'growth: needs a second read'
                             : `${growth >= 0 ? '+' : ''}${growth.toFixed(0)} MB/min over ${(window || 0).toFixed(0)} s`);
  const vram = num(m.vramMb), budget = num(m.vramBudgetMb);
  parts.push(vram === null ? 'VRAM: not readable'
                           : `VRAM ${gb(vram)} of ${gb(budget || 0)}` + (budget ? ` (${(100 * vram / budget).toFixed(0)}%)` : ''));
  const lua = num(m.luaHeapMb);
  parts.push(lua === null ? 'Lua heap: no push yet' : `Lua heap ${lua.toFixed(0)} MB`);
  return parts.join('  ·  ');
}

export function resetMemoryHistory() { history.length = 0; }

// `memory` undefined = a DLL without the field; null = the OS read failed.
export function drawMemory(memory, statusHost, chartHost, now = Date.now()) {
  statusHost.textContent = '';
  chartHost.textContent  = '';
  const status = document.createElement('div');
  if (memory === undefined || memory === null) {
    status.className = 'mem-status dim';
    status.textContent = memory === undefined ? 'memory: this DLL does not report it' : 'memory: the OS read failed';
    statusHost.append(status);
    return;
  }
  const s = memoryStatus(memory);
  status.className = 'mem-status ' + s.level;
  status.textContent = (s.why.length ? s.why.join(', ').toUpperCase() : 'OK') + '  —  ' + memoryLine(memory);
  statusHost.append(status);

  const priv = num(memory.privateMb);
  // A gap (pane switched away, tab hidden) starts the chart over: the x axis is one read per poll.
  if (history.length && now - history[history.length - 1].t > GAP_MS) history.length = 0;
  const prev = history[history.length - 1];
  if (priv !== null && !(prev && now - prev.t < EXTRA_MS)) {
    history.push({ t: now, priv, vram: num(memory.vramMb), budget: num(memory.vramBudgetMb) });
    if (history.length > KEPT) history.splice(0, history.length - KEPT);
  }
  if (history.length < 2) return;

  let top = 1;
  for (const h of history) top = Math.max(top, h.priv, h.vram || 0, h.budget || 0);
  top *= 1.05;
  const x = (i) => PAD + (i / (history.length - 1)) * (W - 2 * PAD);
  const y = (mb) => PAD + (1 - mb / top) * (H - 2 * PAD);
  const line = (key, cls, dash) => {
    const pts = history.map((h, i) => (h[key] === null ? null : `${x(i).toFixed(1)},${y(h[key]).toFixed(1)}`))
                       .filter(Boolean).join(' ');
    if (!pts) return;
    const attrs = { class: cls, fill: 'none', points: pts };
    if (dash) attrs['stroke-dasharray'] = '4 4';
    svg.append(svgEl('polyline', attrs));
  };
  const svg = svgEl('svg', { viewBox: `0 0 ${W} ${H}`, preserveAspectRatio: 'none' });
  line('budget', 'mem-budget', true);
  line('vram', 'mem-vram');
  line('priv', 'mem-ram');
  chartHost.append(svg);
  const n = document.createElement('div');
  n.className = 'note';
  n.textContent = `${history.length} reads, ${((history[history.length - 1].t - history[0].t) / 1000).toFixed(0)} s  ·  axis ${gb(top)}  ·  `
                + 'cyan RAM private  ·  purple VRAM used  ·  amber dashed VRAM budget';
  chartHost.append(n);
}
