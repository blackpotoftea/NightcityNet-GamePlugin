// map-drive.js — the last Drive To's plan on the Map tab: the leg to the nearest road when the car started
// off it, the trip as our road graph routes it, and where it is going (npc-vehicle-mount.md §3, "On the map").
//
// One read, /api/drive/plan, polled by app.js while the Map tab is open. `rowsOf` decides what is drawn with
// no DOM, so it can be tested; `drawDrive` plots it into a group of its own, redrawn only when it changes.
'use strict';

import { svgEl } from '../core/dom.js';
import { wx2sx, wy2sy } from './map-state.js';
import { chipText } from './map-marks.js';

export const DRIVE_COLOUR = { road: '#ff9f40', trip: '#40d0ff', dest: '#40d0ff', ended: '#8a94a6' };

// Plain rows: one per leg (a polyline), then the destination. A leg is dashed when nobody planned it --
// the straight line the drive command was handed, not a route.
export function rowsOf(resp) {
  const plan = resp && resp.plan;
  if (!plan || !Array.isArray(plan.legs)) return [];
  const ended = plan.ended || null;
  const rows = [];
  for (const l of plan.legs) {
    const pts = (l.points || []).filter((p) => Array.isArray(p) && typeof p[0] === 'number' && typeof p[1] === 'number');
    if (pts.length < 2) continue;
    rows.push({ type: 'leg', kind: l.kind === 'road' ? 'road' : 'trip', planned: !!l.planned, points: pts, ended: !!ended });
  }
  if (plan.dest && typeof plan.dest.x === 'number') {
    const who = plan.driverName ? ` (${plan.driverName})` : '';
    const how = ended ? ` -- ${ended.outcome}${ended.leftM >= 0 ? `, ${Math.round(ended.leftM)}m short` : ''}` : '';
    rows.push({ type: 'dest', x: plan.dest.x, y: plan.dest.y, label: (plan.place || 'destination') + who + how, ended: !!ended });
  }
  return rows;
}

export function drawDrive(host, resp, mpp, r) {
  const st = host._drive || (host._drive = { key: '' });
  const rows = rowsOf(resp);
  const key = mpp.toFixed(4) + '|' + JSON.stringify(rows);
  if (key === st.key) return;
  st.key = key;
  host.textContent = '';
  const w = Math.max(1.2, mpp * 2.2);
  for (const row of rows) {
    const col = row.ended ? DRIVE_COLOUR.ended : DRIVE_COLOUR[row.type === 'leg' ? row.kind : 'dest'];
    if (row.type === 'leg') {
      host.appendChild(svgEl('polyline', {
        points: row.points.map(([x, y]) => `${wx2sx(x).toFixed(2)},${wy2sy(y).toFixed(2)}`).join(' '),
        fill: 'none', stroke: col, 'stroke-width': w, 'stroke-linejoin': 'round', opacity: '0.9',
        'stroke-dasharray': row.planned ? '' : `${mpp * 6} ${mpp * 4}`,
      }));
      const [x, y] = row.points[row.points.length - 1];
      host.appendChild(svgEl('circle', { cx: wx2sx(x), cy: wy2sy(y), r: r * 0.9, fill: col }));
    } else {
      const cx = wx2sx(row.x), cy = wy2sy(row.y), s = r * 1.8;
      host.appendChild(svgEl('circle', { cx, cy, r: s, fill: 'none', stroke: col, 'stroke-width': w * 1.2 }));
      host.appendChild(chipText({ x: cx + s * 1.4, y: cy + s * 0.4, fill: col, px: 10, mpp }, row.label));
    }
  }
}
