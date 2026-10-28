// map-poi.js — the named places, drawn over the basemap and switched per category.
//
// SEPARATE FROM map-pins.js ON PURPOSE. Pins are PEOPLE and they move: that layer is rebuilt every
// feed tick. These are PREMISES out of a shipped bake and never move, so they are built once and
// only repositioned when the camera does. Sharing a module would mean rebuilding 238 static marks
// at the feed rate for nothing. What the two DO share is how a mark is drawn — map-marks.js.
//
// The data is web/poi.json (tools/bake_poi_grid.py web) -- the MAPPIN layer of poi_grid.bin, which
// is the half that is a list of PLACES. The World rows are excluded at the bake: 115k barstools and
// crowd markers are density, not premises, and drawing those is the "203 hotels in Charter Hill"
// mistake in pixels.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON } from '../core/api.js';
import { M, wx2sx, wy2sy } from './map-state.js';
import { makeMark, placeMark, uupp } from './map-marks.js';
import { ICONS } from './map-icons.js';

// One colour AND one glyph per kind. Colour alone was not enough: ten hues on a dark map, at 6 px,
// with people pins in the same palette, is a puzzle rather than a legend.
export const KIND_STYLE = {
  bar:         { c: '#f0894f', label: 'bars',         icon: 'bar' },
  food:        { c: '#f0c94f', label: 'food',         icon: 'restaurant' },
  ripperdoc:   { c: '#f0578c', label: 'ripperdocs',   icon: 'doctor' },
  clinic:      { c: '#4fe0c0', label: 'clinics',      icon: 'pharmacy' },
  weapons:     { c: '#d8dde6', label: 'weapons',      icon: 'weapons' },
  clothing:    { c: '#a98ae8', label: 'clothing',     icon: 'clothing-store' },
  vendor:      { c: '#7fb4e8', label: 'vendors',      icon: 'shop' },
  convenience: { c: '#7fa860', label: 'corner shops', icon: 'convenience' },
  hotel:       { c: '#d8a05a', label: 'hotels',       icon: 'lodging' },
  fasttravel:  { c: '#4f9ae8', label: 'fast travel',  icon: 'rail-metro' },
  other:       { c: '#9aa3ad', label: 'other',        icon: 'marker' },
};

// THE LAYER IS ON, THE KINDS ARE OFF. The button being on is what makes the filter row visible and
// the data loaded; which kinds to draw is then one click, and no kind can blanket the map by
// default -- `convenience` alone is 142 of the 238 rows and would BE the layer.
const POI_ON_AT_LOAD = true;

// A name only earns its ink once there is room for it. Past this the marks stay and the labels go --
// the same rule the street names already follow (map.js applyView), for the same reason.
const POI_LABEL_MPP = 5.5;
const MARK_PX = 11;      // the disc, in screen pixels. A glyph is unreadable below about 10.
const LABEL_PX = 10;

export const P = { doc: null, loading: null, on: false, kinds: {}, layer: null, marks: [] };

// The <g> lives INSIDE the basemap svg, before M.pins, so a person always draws on top of a place.
function ensureLayer() {
  if (P.layer && P.layer.isConnected) return P.layer;
  const g = document.createElementNS('http://www.w3.org/2000/svg', 'g');
  g.setAttribute('id', 'ncn-poi');
  M.svg.insertBefore(g, M.pins || null);
  P.layer = g;
  return g;
}

// BUILT ONCE. Nothing here depends on the camera except position and size, which applyPoiScale
// sets, so the feed tick never touches this layer.
function build() {
  const g = ensureLayer();
  g.textContent = '';
  P.marks = [];
  for (const p of P.doc.points) {
    const st = KIND_STYLE[p.k] || KIND_STYLE.other;
    // The tooltip carries what the mark cannot: which slug the bake filed it under. A name alone
    // cannot answer "why is Kashuu Hanten not a bar" -- `foodshops` can.
    const mark = makeMark({
      colour: st.c,
      // A ROUNDED SQUARE, never a circle: map-pins.js draws people as circles and the two layers
      // overlap. Omitting this once made places circles too, which is the one distinction the
      // legend's square swatch promises.
      shape: 'square',
      icon: ICONS[st.icon] || ICONS.marker,
      title: `${p.n} — ${p.k}${p.t ? ' (' + p.t + ')' : ''}`,
    });
    mark.label(p.n, st.c);
    mark.g.setAttribute('data-kind', p.k);
    g.appendChild(mark.g);
    P.marks.push({ mark, x: wx2sx(p.x), y: wy2sy(p.y), kind: p.k });
  }
  applyKindFilter();
}

export function applyPoiScale(mpp) {
  if (!P.on || !P.marks.length || !(mpp > 0)) return;
  const labelPx = mpp <= POI_LABEL_MPP ? LABEL_PX : 0;
  for (const m of P.marks) {
    // Skip the hidden ones: with every kind off this is the whole layer, and a wheel spin should
    // not pay for 238 marks nobody is looking at.
    if (!P.kinds[m.kind]) continue;
    placeMark(m.mark, m.x, m.y, MARK_PX, mpp, labelPx);
  }
}

function currentMpp() {
  return M.svg ? uupp(M.svg) : 1;
}

function applyKindFilter() {
  for (const m of P.marks) m.mark.g.style.display = P.kinds[m.kind] ? '' : 'none';
  // A kind switched ON has never been placed, so it would draw at the origin until the next camera
  // move. Place everything visible now.
  applyPoiScale(currentMpp());
}

// THE LEGEND IS THE FILTER. A separate legend would be a second list to keep in step with this one,
// and the kinds come from the file rather than from a constant here for the same reason the basemap
// layer buttons do: a re-bake that adds a kind must not need a JS edit to become visible.
function buildKindToggles() {
  const host = $('m-poi-kinds');
  if (!host) return;
  host.innerHTML = '';
  for (const row of P.doc.kinds) {
    const st = KIND_STYLE[row.kind] || KIND_STYLE.other;
    if (!(row.kind in P.kinds)) P.kinds[row.kind] = false;
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'poi-kind' + (P.kinds[row.kind] ? ' on' : '');
    b.style.setProperty('--poi-c', st.c);
    b.textContent = `${st.label} ${row.count}`;
    // WHAT A PERSON WOULD SAY to be taken here, straight out of poi_categories.json. Without it the
    // legend says "vendors" and hides that this one button is Junk Shop, Netrunner, Fixer and Joytoy.
    b.title = row.asked_for_as.length
      ? `${row.kind} — asked for as: ${row.asked_for_as.join(', ')}`
      : `${row.kind} — no category asks for this`;
    b.addEventListener('click', () => {
      P.kinds[row.kind] = !P.kinds[row.kind];
      b.classList.toggle('on', P.kinds[row.kind]);
      applyKindFilter();
    });
    host.appendChild(b);
  }
}

/**
 * The POI bake, fetched once for the whole panel -- the map layer and the Location pane share it,
 * and a second fetch is a second copy that can disagree. ONE promise however fast you click, and
 * validated here so a 200 carrying {} cannot reach a renderer. Throws; callers say what that means.
 */
export async function loadPoiDoc() {
  if (P.doc) return P.doc;
  if (!P.loading) P.loading = getJSON('poi.json');
  // THE FETCH THIS CALL IS WAITING ON, remembered. invalidatePoiDoc can land mid-flight (the
  // Location pane's refresh button), and without this the older promise still resolves and writes
  // its stale doc into P.doc -- which the refresh's own loadPoiDoc then short-circuits on and
  // returns, so "refresh" hands back exactly the copy it was asked to discard.
  const mine = P.loading;
  let doc;
  try {
    doc = await mine;
  } catch (e) {
    if (P.loading === mine) P.loading = null;   // a failure must not cache as "asked and answered"
    throw e;
  }
  if (P.loading !== mine) throw new Error('poi.json load superseded');
  if (!doc || !Array.isArray(doc.kinds) || !Array.isArray(doc.points)) {
    P.loading = null;
    throw new Error('poi.json has no kinds/points array');
  }
  P.doc = doc;
  return doc;
}

/**
 * Drop the cached bake so the next loadPoiDoc re-fetches it, for a refresh after a re-bake. Tears
 * the map layer down too: marks built from the old doc are the disagreement loadPoiDoc prevents.
 */
export function invalidatePoiDoc() {
  P.doc = null;
  P.loading = null;
  P.marks = [];
  if (P.layer && P.layer.parentNode) P.layer.parentNode.removeChild(P.layer);
  P.layer = null;
  // AND PUT IT BACK, if the layer was on. Tearing down without this left the button lit, the kind
  // row showing `bars` on, and nothing drawn -- for good, since setPoi is only reached from a click.
  // Returns the promise so a caller can wait; not awaited here because every caller is a button.
  return P.on ? setPoi(true) : Promise.resolve();
}

// LOADED ON FIRST USE. The layer defaults ON, so this runs at map open -- but as a fetch beside the
// 600 KB basemap, not before it, and nothing is drawn until a kind is picked.
export async function setPoi(on) {
  P.on = on;
  const btn = $('m-poi');
  if (btn) btn.classList.toggle('on', P.on);
  const kinds = $('m-poi-kinds');
  if (kinds) kinds.style.display = P.on ? '' : 'none';

  if (!P.on) { if (P.layer) P.layer.style.display = 'none'; return; }
  // No basemap, no layer to hang off. Says so rather than throwing inside ensureLayer.
  if (!M.svg) { console.warn('[map] poi layer wants a basemap that did not load'); return; }

  if (!P.doc) {
    try {
      await loadPoiDoc();
    } catch (e) {
      // NOT SILENT, and not a broken-looking map either: the button goes back off and says why, and
      // P.doc/P.loading stay clear so the next click is a real retry.
      P.doc = null; P.loading = null; P.on = false;
      if (btn) { btn.classList.remove('on'); btn.title = 'poi.json did not load: ' + e; }
      if (kinds) kinds.style.display = 'none';
      console.error('[map] poi.json did not load — run: python tools/bake_poi_grid.py web', e);
      return;
    }
  }
  // The await above can land after the user turned the layer back off; showing it then would leave
  // the map disagreeing with its own button.
  if (!P.on) return;

  // Keyed on the LAYER, not the doc: loadPoiDoc is shared, so the Location pane can load the doc
  // without building the marks, and a doc-keyed guard then skipped the build forever.
  if (!P.layer || !P.layer.isConnected || !P.marks.length) {
    buildKindToggles();
    build();
  }
  if (!P.layer) return;
  P.layer.style.display = '';
  applyPoiScale(currentMpp());
}

/**
 * A place's identity: the bake has no id and 79 rows are called "All Foods", so position tells them
 * apart. One implementation -- row selection, the `#map/<key>` link and places.json's
 * `poi:<Name>@<x>,<y>` must agree, and cmd_web's site_key matches this rounding exactly.
 */
export function poiKey(p) {
  return p ? `${p.n}@${Math.round(p.x)},${Math.round(p.y)}` : '';
}

/**
 * FOCUS ONE PLACE: make sure its kind is drawn, and hand the point back so the caller can centre on
 * it. Returns null when the doc is not loaded or the key matches nothing -- the caller says what
 * that means, because "the bake has no such place" and "the file did not load" are different
 * problems and only one of them is the link's fault.
 */
export function focusPoi(key) {
  const pts = (P.doc && Array.isArray(P.doc.points)) ? P.doc.points : [];
  const hit = pts.find((p) => poiKey(p) === key);
  if (!hit) return null;
  // Switching the kind on is the point of following the link: arriving at a map that is not drawing
  // the thing you clicked is the same as not arriving.
  if (!P.kinds[hit.k]) {
    P.kinds[hit.k] = true;
    const host = $('m-poi-kinds');
    const st = KIND_STYLE[hit.k] || KIND_STYLE.other;
    if (host) {
      for (const b of host.querySelectorAll('.poi-kind')) {
        if (b.textContent.startsWith(st.label + ' ')) b.classList.add('on');
      }
    }
    applyKindFilter();
  }
  return hit;
}

/**
 * Places matching what is typed. Independent of the layer's visibility: the Afterlife must be
 * findable whether or not `bars` is on. Empty query returns nothing, or 238 places bury the people.
 *
 * @param {string} query  what is typed; '' or unloaded data -> no rows
 * @param {{x:number,y:number}|null} origin  V, for the distance column; null leaves distM null
 * @param {number} limit  cap
 * @returns {{rows: Array, matched: number, total: number}}
 */
export function searchPoi(query, origin, limit) {
  const pts = (P.doc && Array.isArray(P.doc.points)) ? P.doc.points : [];
  const q = (typeof query === 'string' ? query : '').trim().toLowerCase();
  if (!q) return { rows: [], matched: 0, total: pts.length };

  // Name AND kind, so "bar" finds every bar and "afterlife" finds the one. The category slug (`t`)
  // is deliberately NOT matched: it is loc-table vocabulary ("foodshops"), and a person typing
  // "food" would get every bar back, which is the exact confusion the kind split just fixed.
  const hits = pts.filter((p) => (p.n && p.n.toLowerCase().includes(q))
                              || (p.k && p.k.toLowerCase().includes(q)));

  const withD = hits.map((p) => ({
    name: p.n, kind: p.k, tag: p.t, x: p.x, y: p.y,
    distM: origin && Number.isFinite(origin.x) && Number.isFinite(origin.y)
      ? Math.hypot(p.x - origin.x, p.y - origin.y) : null,
  }));
  // Nearest first when we know where V is, alphabetical when we do not -- never source order, which
  // is the bake's sort and means nothing to a reader.
  withD.sort((a, b) => (a.distM == null || b.distM == null)
    ? a.name.localeCompare(b.name) : a.distM - b.distM);

  const cap = (typeof limit === 'number' && limit > 0) ? limit : 20;
  return { rows: withD.slice(0, cap), matched: withD.length, total: pts.length };
}

// The colour the list should paint a place's dot, so the swatch beside a search result is the same
// one the map draws it with. Exported rather than re-derived: two tables would drift.
export function kindColour(kind) {
  return (KIND_STYLE[kind] || KIND_STYLE.other).c;
}

export function togglePoi() { return setPoi(!P.on); }
export function initPoi() { return POI_ON_AT_LOAD ? setPoi(true) : Promise.resolve(); }
