// map-streets.js — find a street by name and draw the whole of it.
//
// The basemap cannot answer this: it buckets 3,444 runs into ~40 paths by colour and width, so an
// individual street is not addressable in the SVG. web/streets.json (tools/render_map_svg.py --web)
// maps each of the 208 names to every run that carries it -- a street is rarely one run, Industrial
// Avenue is 22 -- and this draws them as one overlay.
'use strict';

import { getJSON } from '../core/api.js';
import { M, wx2sx, wy2sy } from './map-state.js';

const HILITE = '#ffd166';

export const ST = { doc: null, loading: null, layer: null, name: '', failed: false };

/** The street index, fetched once. Throws; the caller says what that means for its surface. */
export async function loadStreets() {
  if (ST.doc) return ST.doc;
  if (!ST.loading) ST.loading = getJSON('streets.json');
  const mine = ST.loading;
  let doc;
  try {
    doc = await mine;
  } catch (e) {
    if (ST.loading === mine) ST.loading = null;
    throw e;
  }
  if (!doc || !doc.streets) { ST.loading = null; throw new Error('streets.json has no streets'); }
  ST.doc = doc;
  return doc;
}

/**
 * Streets whose name contains `q`. Empty query returns nothing: 208 names with a blank box would
 * bury the people the list is sorted by distance to show.
 */
export function searchStreets(query, limit) {
  const all = (ST.doc && ST.doc.streets) || {};
  const q = (typeof query === 'string' ? query : '').trim().toLowerCase();
  if (!q) return { rows: [], matched: 0, total: Object.keys(all).length };
  const hits = Object.keys(all).filter((n) => n.toLowerCase().includes(q)).sort();
  const cap = (typeof limit === 'number' && limit > 0) ? limit : 12;
  return {
    rows: hits.slice(0, cap).map((n) => ({ name: n, runs: all[n].length })),
    matched: hits.length,
    total: Object.keys(all).length,
  };
}

function ensureLayer() {
  if (ST.layer && ST.layer.isConnected) return ST.layer;
  const g = document.createElementNS('http://www.w3.org/2000/svg', 'g');
  g.setAttribute('id', 'ncn-street');
  // Above the roads, below the places and people: it marks the road, it does not replace the pins.
  const poi = M.svg.querySelector('#ncn-poi');
  M.svg.insertBefore(g, poi || M.pins || null);
  ST.layer = g;
  return g;
}

export function clearStreet() {
  ST.name = '';
  if (ST.layer) ST.layer.textContent = '';
}

/**
 * Light one street up. Returns its world bounds so the caller can frame it, or null when the name
 * is not in the index -- "no such street" and "the file did not load" are different problems.
 */
export function highlightStreet(name) {
  const runs = ST.doc && ST.doc.streets && ST.doc.streets[name];
  if (!runs || !M.svg) return null;
  const g = ensureLayer();
  g.textContent = '';
  ST.name = name;

  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const flat of runs) {
    let d = '';
    for (let i = 0; i + 1 < flat.length; i += 2) {
      const x = flat[i], y = flat[i + 1];
      if (x < x0) x0 = x; if (x > x1) x1 = x;
      if (y < y0) y0 = y; if (y > y1) y1 = y;
      d += (i ? 'L' : 'M') + wx2sx(x).toFixed(1) + ' ' + wy2sy(y).toFixed(1);
    }
    if (!d) continue;
    const p = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    p.setAttribute('d', d);
    p.setAttribute('fill', 'none');
    p.setAttribute('stroke', HILITE);
    // Screen pixels and a round cap: the highlight has to read the same at every zoom, where the
    // road under it is metres and changes width. Non-scaling keeps it a marker, not a second road.
    p.setAttribute('stroke-width', '4');
    p.setAttribute('stroke-linecap', 'round');
    p.setAttribute('stroke-linejoin', 'round');
    p.setAttribute('vector-effect', 'non-scaling-stroke');
    p.setAttribute('opacity', '0.85');
    g.appendChild(p);
  }
  if (!Number.isFinite(x0)) return null;
  return { x0, y0, x1, y1 };
}
