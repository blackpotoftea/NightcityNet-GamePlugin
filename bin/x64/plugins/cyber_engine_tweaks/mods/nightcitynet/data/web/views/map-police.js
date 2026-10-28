// map-police.js — the standing police force on the Map tab: stations, corp and gang bases, the calls being
// answered, where sent units were sent, and every unit where it is now, with a line to where it is going
// (docs/design/police-force.md §3.6, §3.7).
//
// One read, /api/police/force, polled by app.js while the Map tab is open. `rowsOf` decides what is drawn
// with no DOM, so it can be tested; `drawPolice` only plots it, into a group of its own that the world
// redraw does not clear: a unit's nodes are kept and moved, and the marks are redrawn only when they or the
// zoom change.
'use strict';

import { svgEl } from '../core/dom.js';
import { wx2sx, wy2sy } from './map-state.js';
import { chipText } from './map-marks.js';

export const POLICE_COLOUR = { station: '#4f8cff', cruiser: '#4f8cff', beat: '#9db8ff', corp: '#e2b45c', gang: '#d0555f',
                               order: '#ff9f40', call: '#ff4d6d', av: '#7fe0ff', cordon: '#ffd23f', block: '#ffd23f' };
const MARKS = new Set(['station', 'corp', 'gang', 'order', 'call', 'cordon', 'block']);
const ON_CALL = new Set(['responding', 'onScene']);

// What the layer shows, as plain rows: marks with a label, units as dots with an optional line to their goal.
// A unit with no position is left out rather than drawn at the origin.
export function rowsOf(force) {
  const rows = [];
  if (!force || !force.loaded) return rows;
  for (const s of force.stations || []) {
    if (!s.at) continue;
    const hold = s.hold ? `, holds ${s.hold}` : '';
    rows.push({ type: 'station', x: s.at.x, y: s.at.y, label: s.name + (s.source === 'placeholder' ? ' (placeholder' + hold + ')' : hold) });
  }
  for (const b of force.bases || []) {
    if (!b.at) continue;
    rows.push({ type: b.kind === 'corp' ? 'corp' : 'gang', x: b.at.x, y: b.at.y, label: b.name });
  }
  for (const c of force.calls || []) {
    if (!c.at || (c.state !== 'enRoute' && c.state !== 'onScene' && c.state !== 'waiting')) continue;
    rows.push({ type: 'call', x: c.at.x, y: c.at.y, label: `report #${c.report} ${c.state}` });
  }
  // The cordon (police-cordon.md): its circle, and a bar across the road at each roadblock.
  const cd = force.cordon;
  if (cd && typeof cd.x === 'number' && typeof cd.y === 'number' && cd.r > 0) {
    const blocks = (cd.blocks || []).filter((b) => typeof b.x === 'number' && typeof b.y === 'number');
    rows.push({ type: 'cordon', x: cd.x, y: cd.y, r: cd.r, label: `cordon ${Math.round(cd.r)} m, ${blocks.length} roadblocks, ${cd.stage}` });
    for (const b of blocks)
      rows.push({ type: 'block', x: b.x, y: b.y, yaw: b.yaw || 0, across: b.across || 6, label: `roadblock: ${b.cars} cars, ${b.officers} officers` });
  }
  const orders = new Set();
  for (const u of force.units || []) {
    if (!u.order || typeof u.order.x !== 'number') continue;
    const k = Math.round(u.order.x) + ',' + Math.round(u.order.y);
    if (orders.has(k)) continue;
    orders.add(k);
    rows.push({ type: 'order', x: u.order.x, y: u.order.y, label: 'sent' });
  }
  for (const u of force.units || []) {
    if (typeof u.x !== 'number' || typeof u.y !== 'number') continue;
    const row = { type: u.kind === 'cruiser' || u.kind === 'av' ? u.kind : 'beat', x: u.x, y: u.y, state: u.state, id: u.id,
                  onCall: ON_CALL.has(u.state) };
    if (u.to && typeof u.to.x === 'number' && u.state !== 'atStation') row.to = { x: u.to.x, y: u.to.y };
    rows.push(row);
  }
  return rows;
}

function drawMark(g, row, mpp, r) {
  const cx = wx2sx(row.x), cy = wy2sy(row.y), col = POLICE_COLOUR[row.type], s = r * 1.6;
  const w = Math.max(1, mpp * 1.6);
  if (row.type === 'order') {
    g.appendChild(svgEl('path', { d: `M${cx - s} ${cy - s}L${cx + s} ${cy + s}M${cx - s} ${cy + s}L${cx + s} ${cy - s}`,
                                  stroke: col, 'stroke-width': w, fill: 'none' }));
  } else if (row.type === 'call') {
    g.appendChild(svgEl('circle', { cx, cy, r: s * 1.4, fill: 'none', stroke: col, 'stroke-width': w * 1.4 }));
  } else if (row.type === 'cordon') {
    const rr = Math.abs(wx2sx(row.x + row.r) - cx);
    g.appendChild(svgEl('circle', { cx, cy, r: rr, fill: 'none', stroke: col,
                                    'stroke-width': w, 'stroke-dasharray': `${mpp * 6} ${mpp * 4}`, opacity: '0.8' }));
    g.appendChild(chipText({ x: cx + s, y: cy - rr - s, fill: col, px: 9, mpp }, row.label));   // on the rim, not on V
    return;
  } else if (row.type === 'block') {
    // Across the road: the road runs (-sin yaw, cos yaw) in game coords, so across is (cos yaw, sin yaw).
    const t = row.yaw * Math.PI / 180, hx = Math.cos(t) * row.across / 2, hy = Math.sin(t) * row.across / 2;
    g.appendChild(svgEl('line', { x1: wx2sx(row.x - hx), y1: wy2sy(row.y - hy), x2: wx2sx(row.x + hx), y2: wy2sy(row.y + hy),
                                  stroke: col, 'stroke-width': Math.max(2, mpp * 3), 'stroke-linecap': 'round' }));
  } else {
    g.appendChild(svgEl('rect', { x: cx - s, y: cy - s, width: s * 2, height: s * 2, fill: 'none', stroke: col, 'stroke-width': w,
                                  transform: row.type === 'station' ? '' : `rotate(45 ${cx} ${cy})` }));
  }
  g.appendChild(chipText({ x: cx + s * 1.6, y: cy + s * 0.5, fill: col, px: 9, mpp }, row.label));
}

function set(node, attrs) {
  for (const k in attrs) node.setAttribute(k, attrs[k]);
}

export function drawPolice(host, force, mpp, r) {
  const st = host._police || (host._police = { markKey: '', marks: null, units: null, nodes: new Map() });
  if (!st.marks) {
    st.marks = svgEl('g', { class: 'pol-marks' });
    st.units = svgEl('g', { class: 'pol-units' });
    host.appendChild(st.marks);
    host.appendChild(st.units);
  }
  const rows = rowsOf(force);
  const marks = rows.filter((row) => MARKS.has(row.type));
  const key = mpp.toFixed(4) + '|' + marks.map((m) => `${m.type}${Math.round(m.x)},${Math.round(m.y)}${m.label}`).join(';');
  if (key !== st.markKey) {
    st.markKey = key;
    st.marks.textContent = '';
    for (const row of marks) drawMark(st.marks, row, mpp, r);
  }
  const seen = new Set();
  for (const row of rows) {
    if (MARKS.has(row.type)) continue;
    seen.add(row.id);
    let n = st.nodes.get(row.id);
    if (!n) {
      n = { line: svgEl('line', { opacity: '0.5' }), dot: svgEl('circle', { opacity: '0.95' }) };
      st.units.appendChild(n.line);
      st.units.appendChild(n.dot);
      st.nodes.set(row.id, n);
    }
    const cx = wx2sx(row.x), cy = wy2sy(row.y), col = POLICE_COLOUR[row.type];
    set(n.dot, { cx, cy, r: row.type === 'av' ? r * 1.5 : (row.type === 'cruiser' ? r * 1.1 : r * 0.8), fill: col,
                 stroke: row.onCall ? POLICE_COLOUR.call : 'none', 'stroke-width': Math.max(1, mpp * 1.8) });
    if (row.to) {
      set(n.line, { x1: cx, y1: cy, x2: wx2sx(row.to.x), y2: wy2sy(row.to.y), stroke: row.onCall ? POLICE_COLOUR.call : col,
                    'stroke-width': Math.max(0.8, mpp * 1.2), 'stroke-dasharray': `${mpp * 4} ${mpp * 3}`, display: '' });
    } else {
      set(n.line, { display: 'none' });
    }
  }
  for (const [id, n] of st.nodes) {
    if (seen.has(id)) continue;
    st.units.removeChild(n.line);
    st.units.removeChild(n.dot);
    st.nodes.delete(id);
  }
}
