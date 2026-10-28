// perf-capture.js — the Performance Metrics pane's stutter list: /api/perf's `spikes`, the frames over 50 ms the DLL
// kept with what ran in them (docs/design/frame-trace.md §11).
'use strict';

const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const ms  = (v) => (num(v) === null ? '?' : num(v).toFixed(1) + ' ms');

// -> the one-line verdict for a spike: whose time it was, by the share our code took.
export function blame(s) {
  const frame = num(s.ms) || 0;
  const ours  = num(s.oursMs) || 0;
  if (frame <= 0) return 'unknown';
  if (ours >= frame * 0.5) return 'ours';
  if (ours >= frame * 0.1) return 'partly ours';
  return 'not ours';
}

export function spikeLine(s) {
  const parts = [`${ms(s.ms)}  ${blame(s)} (NightCityNet ${ms(s.oursMs)}, Lua ${ms(s.luaMs)})`];
  const ticks = (s.ticks || []).map((t) => `${t.name} ${ms(t.ms)}`);
  if (s.task) ticks.push(`task ${s.task.name} ${ms(s.task.ms)}`);
  parts.push(ticks.length ? ticks.join(', ') : 'no tick of ours over 1 ms');
  const marks = (s.marks || []).map((m) => `${m.name}@${m.at > 0 ? '+' : ''}${m.at}`);
  if (marks.length) parts.push(marks.join(' '));
  const vram = num(s.vramMb), budget = num(s.vramBudgetMb);
  if (vram !== null && budget) parts.push(`VRAM ${(100 * vram / budget).toFixed(0)}%`);
  if (Array.isArray(s.pos)) parts.push(`V at ${s.pos.map((p) => Math.round(p)).join(', ')}`);
  if (!s.playing) parts.push('paused or menu');
  return parts.join('  ·  ');
}

// `spikes` undefined = a DLL without the field.
export function drawCapture(spikes, host) {
  host.textContent = '';
  const head = document.createElement('div');
  head.className = 'note';
  if (!spikes) {
    head.textContent = 'performance capture: this DLL does not report it';
    host.append(head);
    return;
  }
  const list = spikes.spikes || [];
  head.textContent = spikes.enabled
    ? `${spikes.caught || 0} frames over ${spikes.triggerMs} ms caught, ${list.length} kept`
      + (spikes.dropped ? `, ${spikes.dropped} dropped` : '') + '  ·  newest first'
    : 'performance capture is off: Settings → FEATURES → Performance capture'
      + (list.length ? `  ·  ${list.length} kept from before` : '');
  host.append(head);
  for (const s of list) {
    const row = document.createElement('div');
    row.className = 'perf-spike ' + blame(s).replace(' ', '-');
    const ago = num(s.agoS);
    row.textContent = (ago === null ? '' : `${ago.toFixed(0)} s ago  ·  `) + spikeLine(s);
    host.append(row);
  }
}
