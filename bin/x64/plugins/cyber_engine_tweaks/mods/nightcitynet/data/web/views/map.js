// map.js — the basemap: loading it, scaling it, layering it, and moving the camera over it.
//
// Live data does NOT live here. Pins and routes are map-pins.js, so that "how do we draw the city"
// and "what is standing in it right now" stop sharing a 400-line file and a set of globals.
'use strict';

import { $, set } from '../core/dom.js';
import { S } from '../core/store.js';
import { getJSON } from '../core/api.js';
import { M, wx2sx, wy2sy, redraw } from './map-state.js';
// known-layer.js imports nothing, so reaching for it here cannot make the cycle map-state.js warns
// about. The pins half is still off limits.
import { castIndex } from './known-layer.js';
// The places layer. Static bake, its own module — see its header for why it is not map-pins.js.
import { togglePoi, applyPoiScale, initPoi, setPoi, focusPoi } from './map-poi.js';
// The true user-units-per-screen-pixel. Not viewBox.width/clientWidth — see its header.
import { uupp, clientToUser } from './map-marks.js';
import { loadStreets, highlightStreet } from './map-streets.js';

export const MARKUP = `
    <div class="map-wrap card">
      <div class="map-tools">
        <button id="m-fit"    type="button">fit</button>
        <button id="m-follow" type="button" class="on">follow V</button>
        <!-- Built from map-meta.json's layer manifest, not hardcoded: add a <g id="l-*"> in
             render_map_svg.py and its button appears here on the next render. -->
        <span class="map-layers" id="m-layers"></span>
        <!-- PLACES, not people. ON at load, which is what shows the kind row; every kind starts
             off, so the map is unchanged until you pick one. -->
        <button id="m-poi" type="button" title="named places from the POI bake">Points of Interest</button>
        <!-- PEOPLE. Hides the pins, the locator's rungs and their labels -- not V, and not the
             routes: a map with no V on it is not a map. -->
        <button id="m-npc" type="button" class="on" title="people the feed and the locator place">NPCs</button>
        <span class="map-scale" id="m-scale">—</span>
        <!-- Which district the cursor is in. Blank until it is over one, because "nowhere" is an
             answer the Badlands give a lot. -->
        <span class="map-district" id="m-district"></span>
        <span class="map-age"  id="m-age"></span>
      </div>
      <!-- Its own row: ten kind buttons do not fit on the tools line, and hiding them while the
           layer is off keeps the default map exactly as it was. -->
      <div class="map-poi-kinds" id="m-poi-kinds" style="display:none"></div>
      <!-- The basemap is injected here; pins are appended INTO its <svg> so they share its
           coordinate space and cannot drift out of alignment. -->
      <div class="map-stage" id="map-stage">
        <div class="map-loading" id="map-loading">loading basemap…</div>
      </div>
      <div class="map-legend">
        <span><i class="pin-v"></i>V</span>
        <span><i class="pin-known"></i>known</span>
        <span><i class="pin-anon"></i>body</span>
        <span><i class="pin-route"></i>route</span>
        <!-- WHERE THE LOCATOR THINKS PEOPLE ARE, one swatch per rung. The three above are what is
             STREAMED around V; these are the only marks that can speak for somebody who is not
             loaded, and how much to trust one depends entirely on which rung answered. -->
        <span class="legend-sep">|</span>
        <span><i class="pin-loc pin-loc-live"></i>seen now</span>
        <span><i class="pin-loc pin-loc-virtual"></i>travelling</span>
        <span><i class="pin-loc pin-loc-placed"></i>we placed them</span>
        <span><i class="pin-loc pin-loc-parked"></i>where they stopped</span>
        <span><i class="pin-loc pin-loc-schedule"></i>authored</span>
        <!-- A road's COLOUR is its class now, and a palette nobody can read is a palette that says
             nothing. Four rungs, not the table's twenty: these are the ones a reader has to tell
             apart to follow a route. -->
        <span class="legend-sep">|</span>
        <span><i class="road-sw road-motorway"></i>motorway</span>
        <span><i class="road-sw road-primary"></i>primary</span>
        <span><i class="road-sw road-minor"></i>street</span>
        <span><i class="road-sw road-lane"></i>game lane</span>
        <span class="attrib" id="map-attrib"></span>
      </div>
    </div>

    <div class="card side near-list">
      <div class="card-head"><span>SEARCH</span><span class="right" id="near-count">0</span></div>
      <!-- PEOPLE AND PLACES, both. With nothing typed this is the nearest people, sorted by
           distance and cut at 40, so somebody two districts away is on the map and off the list.
           Searching is how you get to them: it runs over every row the locator holds, by name AND
           by id (half have only an id), and over every named POI in the bake. -->
      <input id="near-filter" type="search" placeholder="find a person or a place…" autocomplete="off">
      <!-- What is NOT on screen: how much the search matched, or how much the cut dropped. The
           count in the head is the population (streamed bodies), a different quantity from these
           rows, so it cannot answer that. -->
      <div class="near-note" id="near-note" style="display:none"></div>
      <div class="near" id="near"></div>
      <p class="empty" id="near-empty">open the Map tab in-game to start the feed</p>
    </div>`;

export function wire() {
  // redraw(), not renderNearby(): the camera half must not import the pins half (map-state.js).
  $('near-filter').oninput = (e) => { M.near = e.target.value; redraw(); };
  $('m-fit').onclick = () => fitAll();
  $('m-poi').onclick = () => togglePoi();
  $('m-npc').onclick = (e) => {
    M.showNpcs = M.showNpcs === false;
    e.target.classList.toggle('on', M.showNpcs);
    // A redraw, not a display flip on the live group: renderWorld rebuilds the group every feed
    // tick and would put it straight back. The flag is what the rebuild reads.
    redraw();
  };
  $('m-follow').onclick = (e) => {
    M.follow = !M.follow;
    e.target.classList.toggle('on', M.follow);
    if (M.follow && S.world && S.world.player) { centreOn(S.world.player.x, S.world.player.y, Math.min(M.view.w, 600)); redraw(); }
  };
  // A ResizeObserver ON THE STAGE, not a window resize listener. It fires for a window resize AND
  // for the tab becoming visible again (0x0 -> sized), which is the case a window listener cannot
  // see: applyView bails while the tab is hidden, so something has to re-run it on the way back.
  const stage = $('map-stage');
  if (stage && window.ResizeObserver) {
    new ResizeObserver(() => { if (M.svg) { applyView(); redraw(); } }).observe(stage);
  } else {
    window.addEventListener('resize', () => { if (M.svg) { applyView(); redraw(); } });
  }
}



export async function ensureBasemap() {
  if (M.svg) return;
  // AWAITING IT HAS TO MEAN WAITING. The guard used to early-RETURN while a load was in flight, so
  // a second caller resolved instantly with M.svg still null -- setTab fires this un-awaited and
  // showPoi awaits it one line later, which put showPoi past the guard with no map to centre and
  // the link silently did nothing. Hand the in-flight promise back instead.
  if (M.loading) return M.loadingPromise;
  M.loading = true;
  let settle;
  M.loadingPromise = new Promise((res) => { settle = res; });
  try {
    // THE MANIFEST FIRST, then the basemap by its stamp -- not both at once. force-cache is right
    // for 650 KB that changes once a month, and it also meant a re-render NEVER reached the browser:
    // measured, the tab kept serving a 623 KB map with none of the new labels while the server had
    // a 659 KB one, and a hard reload did not help because force-cache prefers the cache anyway.
    // `?v=<sha1 of the svg>` makes a changed render a different URL and an unchanged one the same.
    // Costs one round trip for the 1 KB manifest, which is the price of the map being current.
    const meta = await getJSON('map-meta.json');
    const svgText = await fetch('map.svg' + (meta.stamp ? '?v=' + encodeURIComponent(meta.stamp) : ''),
                                { cache: 'force-cache' }).then((r) => r.text());
    M.meta = meta;

    const stage = $('map-stage');
    stage.innerHTML = svgText;
    const svg = stage.querySelector('svg');
    if (!svg) throw new Error('map.svg has no <svg> root');
    M.svg = svg;

    // The meta and the SVG are produced by the same tool run but committed as two files, so a
    // re-render with a different pad would silently put every pin in the wrong place. Cheap check,
    // loud failure — misaligned dots on a city map are almost impossible to spot by eye.
    const vb = (svg.getAttribute('viewBox') || '').split(/\s+/).map(Number);
    if (vb.length === 4 && (Math.abs(vb[2] - meta.spanX) > 2 || Math.abs(vb[3] - meta.spanY) > 2)) {
      console.error('[map] map-meta.json does not match map.svg viewBox — pins WILL be misaligned',
                    { meta: [meta.spanX, meta.spanY], viewBox: vb.slice(2) });
    }

    normaliseBasemapScale(svg, meta);

    // The police force's own group, under the pins: the world redraw clears the pins, not this (police-force.md §3.7).
    M.police = document.createElementNS('http://www.w3.org/2000/svg', 'g');
    M.police.setAttribute('id', 'ncn-police');
    svg.appendChild(M.police);

    // The last Drive To's plan (map-drive.js), also under the pins and kept across the world redraw.
    M.drive = document.createElementNS('http://www.w3.org/2000/svg', 'g');
    M.drive.setAttribute('id', 'ncn-drive');
    svg.appendChild(M.drive);

    M.pins = document.createElementNS('http://www.w3.org/2000/svg', 'g');
    M.pins.setAttribute('id', 'ncn-pins');
    svg.appendChild(M.pins);

    buildLayerToggles(svg, meta);

    M.view = { x: vb[0] || 0, y: vb[1] || 0, w: vb[2] || meta.spanX, h: vb[3] || meta.spanY };
    applyView();
    wireMapInput();

    // The places layer defaults on, which is what puts its kind row on screen. Not awaited: a slow
    // poi.json must not hold up the basemap, and nothing is drawn until a kind is picked anyway.
    initPoi();

    const a = meta.attribution || {};
    // ODbL: the basemap is a DERIVED DATABASE of the Night City Navigator survey and the licence
    // requires the attribution to travel with it. It is not decoration — do not remove it.
    $('map-attrib').textContent = a.geometry || '';

    // WHO HAS A FACE. One request, cached for the session: the pins need to know before they draw,
    // and asking per pin would be forty requests a redraw, most of them 404s. A failure here is not
    // a map failure -- every pin simply falls back to a dot.
    try { M.portraits = await getJSON('api/portraits'); }
    catch (e) { M.portraits = {}; }

    // WHAT THE AUTHORED CAST IS CALLED. Same deal: one request, and a failure costs names, not the
    // map -- every pin the cast would have named falls back to its key, which is what it drew before
    // this existed. The feed names the people the SAVE knows; this names the ones a file does.
    try { M.cast = castIndex(await getJSON('api/npcs')); }
    catch (e) { M.cast = null; }
  } catch (e) {
    // textContent, not innerHTML. e.message used to be the constant 'HTTP <status>'; getJSON now
    // carries the SERVER's sentence, so this became a path where response text reached innerHTML.
    const stage = $('map-stage');
    stage.textContent = '';
    const d = document.createElement('div');
    d.className = 'map-loading';
    d.textContent = 'basemap failed: ' + ((e && e.message) || e);
    stage.append(d);
  } finally {
    M.loading = false;
    M.loadingPromise = null;
    settle();            // resolves whether the basemap loaded or failed: the wait is over either way
  }
  // OUTSIDE the catch on purpose. A bug while drawing pins is not a basemap failure, and letting it
  // land in that catch replaces a perfectly good map of Night City with an error string -- which is
  // exactly what happened the first time this ran, and it hid the real stack.
  redraw();
}

// THE BASEMAP WAS DRAWN FOR ONE FIXED ZOOM — or it used to be. render_map_svg.py sized every stroke
// and label in WORLD UNITS, correct for a file you open and look at whole, wrong the moment a
// viewBox zooms: at a 600 m view those strokes became 30 px ribbons and the street names covered
// half of Watson. This function converted them.
//
// The bake now emits stroke widths in SCREEN PIXELS with vector-effect=non-scaling-stroke and says
// so via meta.strokeUnits. WHICH MAKES THE CONVERSION ACTIVELY HARMFUL: dividing px by mppDesign a
// second time renders the entire city as 0.4 px hairlines. Hence the guard rather than a deletion —
// an older map.svg sitting in a deployed data/web still needs the old path.
//
// Text is different and still needs doing here: a font-size cannot be non-scaling, so its designed
// px is remembered and re-derived on every view change in applyView().
export function normaliseBasemapScale(svg, meta) {
  const mppDesign = meta.spanX / (meta.designWidth || 2400);

  // ASK THE FILE, NOT ONLY THE MANIFEST. meta.strokeUnits is the declaration and stays
  // authoritative -- but the two files are written together and read separately, so they can drift,
  // and they already did: the --web bake emitted non-scaling-stroke while the manifest carried no
  // strokeUnits at all. The guard read undefined !== 'px', converted anyway, and drew Night City in
  // 0.4 px hairlines that still look like a map. The SVG cannot lie about its own strokes, so it is
  // the fallback.
  const strokesArePx = meta.strokeUnits === 'px' ||
                       !!svg.querySelector('[vector-effect="non-scaling-stroke"]');

  if (!strokesArePx) {
    for (const p of svg.querySelectorAll('path, polyline, rect, circle')) {
      const w = parseFloat(p.getAttribute('stroke-width'));
      if (!(w > 0)) continue;
      p.setAttribute('stroke-width', Math.max(0.35, w / mppDesign).toFixed(2));
      p.style.vectorEffect = 'non-scaling-stroke';
    }
  }

  // STROKES AND TEXT ARE INDEPENDENT, and coupling them is wrong in both bakes. The --web renderer
  // moved STROKE widths to screen pixels; font-size is still authored in WORLD units in either
  // generation (a street label is 42.1, which is ~9 px at the 2400 design width). Reading strokesArePx
  // here made every label render at its world number -- 42 px street names, a 51 px entity label
  // covering half of Watson -- which reads as "the map is broken" rather than as a unit mix-up.
  // `text, tspan` -- a tspan carrying its OWN font-size overrides its parent, so selecting only
  // <text> rescales the label and leaves the run inside it at its authored world size. The locator's
  // entity labels are exactly that shape (`panam <tspan>last_seen (live at save time)</tspan>`), and
  // the symptom is one 86 px caption lying across the city while every street name is correct.
  // Each label's world box, measured ONCE, so applyView can cull without touching the DOM. Taken
  // from the textPath's own path where there is one, else from the text's x/y -- getBBox on a
  // <text> forces the layout this exists to avoid.
  M.texts = [];
  for (const t of svg.querySelectorAll('text, tspan')) {
    const fs = parseFloat(t.getAttribute('font-size') || getComputedStyle(t).fontSize);
    if (!(fs > 0)) continue;
    const cls = t.getAttribute('class') || '';
    const rec = { el: t, px: Math.max(7, fs / mppDesign),
                  cased: cls.includes('slabel') || cls.includes('dlabel'),
                  len: (t.textContent || '').length,
                  mid: t.getAttribute('text-anchor') === 'middle',
                  onPath: false, fs: 0 };
    const tp = t.querySelector && t.querySelector('textPath');
    const href = tp && (tp.getAttribute('href') || tp.getAttribute('xlink:href'));
    const path = href && svg.querySelector(href);
    if (path) {
      const b = path.getBBox();
      rec.bx = b.x; rec.by = b.y; rec.bx2 = b.x + b.width; rec.by2 = b.y + b.height;
      rec.onPath = true;
      // The bake cut that window to hold the name at ITS font size; the viewer draws it far
      // smaller. Unscaled, the collision box overstated a street name ~9x at a street zoom and
      // dropped names that had room. See street_label_paths in render_map_svg.py.
      rec.bakeFs = fs;
    } else {
      const x = parseFloat(t.getAttribute('x')), y = parseFloat(t.getAttribute('y'));
      if (Number.isFinite(x) && Number.isFinite(y)) {
        rec.bx = x; rec.by = y; rec.bx2 = x; rec.by2 = y;
      }
    }
    M.texts.push(rec);
  }

  // The designed px of every basemap stroke, for applyStrokeWeight. Read AFTER the branch above so
  // it records the final width, and before M.pins exists so a pin is never tapered with the city.
  // NON-SCALING STROKES ONLY. Their width is in screen pixels, which is what the taper is a rule
  // about. The bake also emits two locator rings as plain <circle> strokes in WORLD units -- the
  // viewBox already shrinks those when you zoom out, and tapering them shrank them twice until they
  // lost their outline at city zoom.
  // Both spellings: the bake writes the ATTRIBUTE, and the legacy branch above sets the STYLE on
  // paths it converted, so a selector on either alone misses half the map on one of the two bakes.
  M.strokes = [];
  // Roads first: their group carries data-w, the real width in metres, and they are NOT
  // non-scaling -- applyStrokeWeight floors them rather than tapering them.
  // Roads are strokes on the centreline, in world metres, so they scale with the zoom. `cw` on a
  // casing is its metres per side; data-w is the road's own width on both passes, so the pair
  // floors from one number and the outline cannot outgrow the road it outlines.
  for (const g of svg.querySelectorAll('#l-road [data-w]')) {
    const world = parseFloat(g.getAttribute('data-w'));
    const p = g.querySelector('use, path');
    if (!p || !(world > 0)) continue;
    const cw = g.getAttribute('data-pass') === 'c' ? parseFloat(g.getAttribute('data-c')) || 0 : 0;
    M.strokes.push({ el: p, world, cw });
  }
  for (const p of svg.querySelectorAll('path, polyline, rect, circle')) {
    if (p.getAttribute('vector-effect') !== 'non-scaling-stroke'
        && p.style.vectorEffect !== 'non-scaling-stroke') continue;
    const w = parseFloat(p.getAttribute('stroke-width'));
    if (w > 0) M.strokes.push({ el: p, px: w });
  }

  collectLabelLayer(svg);
}

// EVERY LABEL IN ONE LAYER, DRAWN LAST.
//
// The bake puts street names in <g id="l-label"> but leaves POI and locator-entity labels as direct
// children of the <svg>, interleaved with the geometry that was emitted around them. Two
// consequences, both visible: a label can be painted UNDER a building or a road drawn after it, and
// the "label" toggle only hides some of the text on screen -- which reads as the button being broken.
//
// So the viewer reparents them. Text is moved into the existing l-label group (keeping that toggle
// authoritative rather than inventing a second one), and the group is moved to the end of the
// document so it paints above every geometry layer. Our live pins are appended after it, because a
// street name must never cover the dot the panel exists to show.
export function collectLabelLayer(svg) {
  let layer = svg.querySelector('#l-label');
  if (!layer) {
    layer = document.createElementNS('http://www.w3.org/2000/svg', 'g');
    layer.setAttribute('id', 'l-label');
    layer.setAttribute('class', 'layer');
    layer.setAttribute('data-layer', 'label');
    svg.appendChild(layer);
  }

  // Snapshot first: moving nodes while iterating a live list skips half of them. A text already in
  // a layer of its OWN is left there -- swept up too, `l-district-label` arrived empty and its
  // toggle did nothing, and the names could only be hidden by the unrelated `label` button.
  const orphans = [...svg.querySelectorAll('text')]
    .filter((t) => t.parentNode !== layer && !t.closest('[data-layer]'));
  for (const t of orphans) layer.appendChild(t);

  svg.appendChild(layer);      // last child == on top
  M.labelLayer = layer;
  M.labelsMoved = orphans.length;
}

// LAYERS COME FROM THE FILE, NOT FROM A LIST IN HERE. render_map_svg.py wraps each in
// <g id="l-NAME" data-layer="NAME"> and names them in map-meta.json, so adding one to the bake makes
// a button appear on the next render with no JS change. A hardcoded list here would go stale the
// first time the basemap gained something.
//
// Buildings and green start OFF: at city zoom they are 687 filled shapes that turn the whole map to
// texture, and the roads are what the dots need to be read against.
// `label` is OFF by default now. The bake's street names are dense enough that at any zoom which
// shows more than one district they form a grey wash across the roads, and the pins -- the only
// thing this view exists for -- have to be picked out of it. The toggle is still there for when you
// want to read where somebody actually is.
const LAYER_DEFAULT_OFF = new Set(['building', 'green', 'cliff', 'label']);

// The smallest a label may render, in screen pixels. 9 px is what the bake's own numbers
// produce and it is not readable at arm's length on a second screen; 12 is.
const LABEL_MIN_PX = 12;

export function buildLayerToggles(svg, meta) {
  const host = $('m-layers');
  if (!host) return;
  host.innerHTML = '';
  M.layers = {};

  for (const name of (meta.layers || [])) {
    // BY ATTRIBUTE, not by id: `arrow` is one group PER DECK, because an arrow has to be covered by
    // the road passing over it. Every other layer is still exactly one group and reads the same.
    const gs = [...svg.querySelectorAll(`[data-layer="${CSS.escape(name)}"]`)];
    if (!gs.length) continue;               // named in the meta but absent from this render
    const on = !LAYER_DEFAULT_OFF.has(name);
    for (const g of gs) g.style.display = on ? '' : 'none';
    M.layers[name] = on;

    const b = document.createElement('button');
    b.type = 'button';
    b.textContent = name.replace('district-label', 'dist·name').replace('district', 'district');
    b.className = on ? 'on' : '';
    b.title = 'toggle the ' + name + ' layer';
    b.addEventListener('click', () => {
      M.layers[name] = !M.layers[name];
      for (const g of gs) g.style.display = M.layers[name] ? '' : 'none';
      b.classList.toggle('on', M.layers[name]);
      // The zoom gate owns the arrow layer's display, so switching it back on has to re-ask --
      // otherwise a toggle at city zoom shows arrows the gate had already decided against.
      if (name === 'arrow' || name === 'road') applyRoadDetail(M.lastMpp);
    });
    host.appendChild(b);
  }
}

// THINNING BY ZOOM, which a single baked file cannot decide for itself. Every minor road drawn at a
// 10 km view is a grey smear that hides the arterials; the same roads are the whole point at 300 m.
// The bake tags each road group data-road=major|mid|minor precisely so this is a display decision
// rather than a re-render.
export function applyRoadDetail(mpp) {
  if (!M.svg) return;
  // The arrows are 3-9 m long: past about 2 m a pixel they are specks ON a road that is itself at
  // its one-pixel floor, so they only subtract. Gated even when roads are hidden, or the direction
  // marks would be left floating over an empty ground.
  if (M.layers) {
    const want = M.layers.arrow !== false && M.layers.road !== false && mpp < 2.0;
    for (const g of M.svg.querySelectorAll('[data-layer="arrow"]')) {
      g.style.display = want ? '' : 'none';
    }
  }
  if (!M.layers || M.layers.road === false) return;
  // Thresholds are in TRUE metres per screen pixel. They read 8 and 3 while mpp was the width-only
  // estimate, which ran ~2.1x low on this panel; these are the same visual cut-offs, in real units.
  const show = { major: true, mid: mpp < 16, minor: mpp < 6 };
  for (const g of M.svg.querySelectorAll('#l-road [data-road]')) {
    let on = show[g.getAttribute('data-road')];
    if (on && g.getAttribute('data-pass') === 'c') {
      // Below this the road is a line and an outline on a line just eats it. Measured -- a 6.5 m
      // street floored to 1.35 px of fill sat inside 2.5 px of casing.
      on = parseFloat(g.getAttribute('data-w')) / mpp >= CASING_MIN_FILL_PX;
    }
    g.style.display = on ? '' : 'none';
  }
}

const STROKE_MIN_PX = 0.7;    // below this a road stops reading as a line at all
const CASING_MIN_PX = 0.4;
// A CASING SEPARATES RIBBONS, and below this many pixels of fill there are no ribbons to separate --
// the outline just eats the road. Measured at city zoom: a 6.5 m street floored to 1.35 px of fill
// came out inside 2.5 px of casing, so the network rendered dark instead of disappearing.
const CASING_MIN_FILL_PX = 2.5;

// A ROAD IS AS WIDE AS THE ROAD IS. The bake gives each one its real width in metres (data-w), and
// the viewBox is in metres, so zooming in widens it like the thing it draws. The only correction is
// a FLOOR: below about a pixel a street stops being a line, so at city zoom the network would
// disappear instead of reading as a web. max(real, floor) does both -- no taper, no magic curve.
export function applyStrokeWeight(mpp) {
  if (!(mpp > 0)) return;
  const floor = STROKE_MIN_PX * mpp;              // a screen pixel, expressed in world units
  const cfloor = CASING_MIN_PX * mpp;
  for (const s of (M.strokes || [])) {
    if (!s.world) {
      s.el.setAttribute('stroke-width', s.px.toFixed(2));      // non-road: screen px, non-scaling
    } else {
      const fill = Math.max(s.world, floor);
      s.el.setAttribute('stroke-width', (s.cw ? fill + 2 * Math.max(s.cw, cfloor) : fill).toFixed(2));
    }
  }
}

// ONE RENDER PER FRAME, however many events arrive. A wheel spin fires a dozen events back to back
// and each was doing a full applyView + pin rebuild: measured, 559 ms for a 12-event spin, 46.6 ms
// an event. Nobody sees the intermediate states -- they are overwritten before a frame is painted --
// so coalesce and render the latest.
//
// `pins` because a DRAG does not need them: pins live in the SVG's own coordinate space and move
// with the viewBox for free. Only a ZOOM changes their size, and rebuilding them on a pan was 13 ms
// a frame for a picture that could not have changed.
let viewRaf = 0;
let viewWantsPins = false;
export function scheduleView(pins) {
  viewWantsPins = viewWantsPins || !!pins;
  if (viewRaf) return;
  const later = (typeof requestAnimationFrame === 'function')
    ? requestAnimationFrame : ((fn) => setTimeout(fn, 16));
  viewRaf = later(() => {
    viewRaf = 0;
    const wanted = viewWantsPins;
    viewWantsPins = false;
    applyView();
    if (wanted) redraw();
  }) || 1;
}

export function applyView() {
  const v = M.view;
  M.svg.setAttribute('viewBox', `${v.x} ${v.y} ${v.w} ${v.h}`);
  // Metres per SCREEN pixel, for the readout, for keeping marks a constant size, and for re-deriving
  // label sizes so they read the same at every zoom. A user unit here IS a metre, so uupp() is it.
  const mpp = uupp(M.svg);
  // NOT MEASURABLE = NOTHING TO SIZE. A hidden tab has no CTM, and writing a guessed scale into
  // every font-size and stroke-width there is how the map came back as hairlines after a resize on
  // another tab. The ResizeObserver in wire() re-runs this the moment the stage has a size again.
  if (!(mpp > 0)) return;

  // SIZING depends on the zoom, PLACEMENT on where you are. A pan does the second only: dragging
  // re-sized 257 labels and every stroke every frame for an answer that had not changed.
  const zoomed = mpp !== M.lastMpp;
  M.lastMpp = mpp;
  placeLabels(v, mpp);
  if (!zoomed) return;

  // Two decimals under a metre, or the readout says "0.0 m/px" at the zoom where it matters most.
  $('m-scale').textContent = mpp.toFixed(mpp < 1 ? 2 : 1) + ' m/px';
  applyRoadDetail(mpp);
  applyStrokeWeight(mpp);
  applyPoiScale(mpp);

}

// WHICH LABELS ARE DRAWN, and it is two questions. OFF SCREEN is the cheap one: a street name on a
// textPath is the most expensive node on this map -- the browser measures the path and places every
// glyph -- so one that cannot be seen is not laid out at all.
//
// OVERLAPPING is the one you notice. 105 of them were in view at a district zoom, printed on top of
// each other; a map that shows every name shows none of them. So the survivors are chosen biggest
// first and a name is dropped when its box is already taken -- what a cartographer does by hand.
//
// Sizing is per LABEL, not per zoom: a pan reveals names that were never sized. See `sizedAt`.
function placeLabels(v, mpp) {
  const zoom  = M.meta ? M.meta.spanX / v.w : 1;          // 1 = the whole city in view
  const boost = Math.min(2.4, Math.max(1, 0.95 + 0.26 * Math.log2(Math.max(1, zoom))));
  const pad = v.w * 0.15;      // a label's anchor can sit outside the view while its text runs in
  const x0 = v.x - pad, x1 = v.x + v.w + pad, y0 = v.y - pad, y1 = v.y + v.h + pad;
  const tooFar = mpp > 12;     // past this every label in the city lands on the same 40 pixels

  const cands = [];
  for (const t of (M.texts || [])) {
    if (tooFar || (t.bx != null && (t.bx > x1 || t.bx2 < x0 || t.by > y1 || t.by2 < y0))) {
      t.el.style.display = 'none';
      continue;
    }
    t.fs = Math.min(30, Math.max(LABEL_MIN_PX, t.px * boost)) * mpp;
    cands.push(t);
  }
  // Biggest first, so a district beats a street and a street beats a side road -- the bake's own
  // hierarchy decides who survives a collision rather than document order.
  cands.sort((a, b) => b.fs - a.fs);

  const kept = [];
  for (const t of cands) {
    const box = labelBox(t);
    let clash = false;
    for (let i = 0; i < kept.length && !clash; i++) {
      const k = kept[i];
      clash = box[0] < k[2] && k[0] < box[2] && box[1] < k[3] && k[1] < box[3];
    }
    if (clash) { t.el.style.display = 'none'; continue; }
    kept.push(box);
    t.el.style.display = '';
    // PER LABEL, not per zoom. Gated on the global `resize` flag, a name first REVEALED by a pan --
    // off-screen, or dropped by the collision pass at the last zoom -- was shown having never been
    // sized, so it drew at the bake's world font-size: 56 for a street, 130 for a district, which
    // at 0.5 m/px is ~112 px and ~260 px against the 12-30 this is choosing between.
    if (t.sizedAt === mpp) continue;
    t.sizedAt = mpp;
    t.el.setAttribute('font-size', t.fs.toFixed(2));
    // The casing is a fraction of the text, so it stays a casing at every zoom. The class sets the
    // colours (render_map_svg.py's <style>); only the width has to follow the size.
    if (t.cased) t.el.setAttribute('stroke-width', (t.fs * 0.22).toFixed(2));
  }
}

// A label's world box. A textPath already has one -- its own path -- and only needs height; a point
// label is estimated from its length, because getBBox would force the layout this all exists to
// avoid.
function labelBox(t) {
  const h = t.fs * 1.15;
  if (t.onPath) {
    // Shrink the baked window to the size the name is actually drawn at, about its own centre.
    const k = t.bakeFs > 0 ? Math.min(1, t.fs / t.bakeFs) : 1;
    const cx = (t.bx + t.bx2) / 2, cy = (t.by + t.by2) / 2;
    const hw = (t.bx2 - t.bx) * k / 2, hh = (t.by2 - t.by) * k / 2;
    return [cx - hw, cy - hh - h * 0.5, cx + hw, cy + hh + h * 0.5];
  }
  const w = (t.len || 1) * 0.62 * t.fs;
  const x = t.mid ? t.bx - w / 2 : t.bx;
  return [x, t.by - h * 0.8, x + w, t.by + h * 0.3];
}

// FIT THE PEOPLE, NOT THE PROJECTION.
//
// This used to set the view to the basemap's whole span -- 11.2km x 12.1km, because the survey
// reaches far past the playable city. Night City itself is a corner of that, so "fit" zoomed out
// PAST everything the map is about and every pin became a speck on empty ground. It read as a blank
// map with a diamond on it.
//
// So frame what is actually drawn: V, plus every place the locator can put someone. Points outside
// the basemap are skipped -- a schedule row 1.5km north of the survey's top edge (Character.Padre,
// y=6114 against a ceiling of 4642) cannot be drawn here at all, and letting it into the box would
// re-create the same emptiness for one unplottable row.
export function fitAll() {
  const w = S.world || {};
  const meta = M.meta;
  const inMap = (p) => p && typeof p.x === 'number' && typeof p.y === 'number'
                     && p.x >= meta.x0 && p.x <= meta.x1 && p.y >= meta.y0 && p.y <= meta.y1;

  const pts = [];
  if (inMap(w.player)) pts.push(w.player);
  for (const k of (Array.isArray(w.known) ? w.known : [])) if (inMap(k)) pts.push(k);

  if (pts.length >= 1) {
    const xs = pts.map((p) => wx2sx(p.x)), ys = pts.map((p) => wy2sy(p.y));
    // A floor, so one person alone does not zoom to a street corner; and a margin so nobody sits on
    // the frame edge.
    const pad = 260;
    const x0 = Math.min(...xs) - pad, x1 = Math.max(...xs) + pad;
    const y0 = Math.min(...ys) - pad, y1 = Math.max(...ys) + pad;
    const boxW = Math.max(600, x1 - x0), boxH = Math.max(600, y1 - y0);
    // Keep the viewport's aspect, or the SVG letterboxes and the padding stops meaning anything.
    const aspect = (M.svg.clientHeight || 600) / (M.svg.clientWidth || 800);
    const vw = Math.max(boxW, boxH / aspect), vh = vw * aspect;
    M.view = { x: (x0 + x1) / 2 - vw / 2, y: (y0 + y1) / 2 - vh / 2, w: vw, h: vh };
  } else {
    M.view = { x: 0, y: 0, w: meta.spanX, h: meta.spanY };
  }

  M.follow = false; $('m-follow').classList.remove('on');
  applyView(); redraw();
}

/**
 * OPEN THE MAP ON ONE PLACE, for `#map/<key>` -- the Location pane's "show on map", and any pasted
 * link. Awaits the basemap because this is usually the FIRST time the Map tab has been opened, so
 * M.view does not exist yet and centreOn would throw; awaits the POI layer for the same reason its
 * doc may not be fetched. focusPoi then switches that kind on, since arriving at a map which is not
 * drawing the thing you clicked is the same as not arriving.
 *
 * Follow stops: the camera was moved deliberately, and leaving it on would snap back to V within a
 * tick and look like the link had failed.
 */
export async function showPoi(key) {
  if (!key) return false;
  await ensureBasemap();
  if (!M.svg || !M.view) return false;
  await setPoi(true);
  const p = focusPoi(key);
  if (!p) {
    // NOT SILENT: a link to a place the bake no longer holds is a real answer, and a map that just
    // sits where it was gives the reader nothing to act on.
    console.warn('[map] no place in the bake for ' + key + ' — re-bake, or the link is stale');
    return false;
  }
  M.follow = false;
  $('m-follow').classList.remove('on');
  centreOn(p.x, p.y, 300);
  redraw();
  return true;
}

/**
 * Draw a whole street and frame it. Streets are long and thin -- Industrial Avenue is 22 runs --
 * so this fits the bounds rather than centring on a point, or you land mid-street at a zoom that
 * shows none of it.
 */
export async function showStreet(name) {
  if (!name) return false;
  await ensureBasemap();
  if (!M.svg || !M.view) return false;
  try {
    await loadStreets();
  } catch (e) {
    console.error('[map] streets.json did not load — re-run: python tools/render_map_svg.py --web', e);
    return false;
  }
  const b = highlightStreet(name);
  if (!b) { console.warn('[map] no street named ' + name); return false; }
  // FIT, not centre: a street is long and thin, so the span has to cover whichever axis it runs
  // along -- centring on its midpoint at the current zoom would frame a few metres of a 2 km road.
  // THE STAGE's aspect, not the view's. preserveAspectRatio letterboxes, so a viewBox shaped unlike
  // the stage shows more of one axis and NONE of the other -- the same reason fitAll asks the stage.
  const ar = (M.svg.clientHeight || 600) / (M.svg.clientWidth || 800);
  const pad = Math.max(60, Math.max(b.x1 - b.x0, b.y1 - b.y0) * 0.15);
  const w = Math.max(120, (b.x1 - b.x0) + pad * 2, ((b.y1 - b.y0) + pad * 2) / ar);
  const h = w * ar;
  M.view = {
    x: wx2sx((b.x0 + b.x1) / 2) - w / 2,
    y: wy2sy((b.y0 + b.y1) / 2) - h / 2,
    w, h,
  };
  M.follow = false;
  $('m-follow').classList.remove('on');
  applyView();
  redraw();
  return true;
}

export function centreOn(wx, wy, span) {
  const w = span || M.view.w, h = (span || M.view.w) * (M.view.h / M.view.w);
  M.view = { x: wx2sx(wx) - w / 2, y: wy2sy(wy) - h / 2, w, h };
  applyView();
}

// THE DISTRICTS, read out of their own paths. The bake already draws one per district; parsing the
// `d` back is cheaper than shipping a second copy of the same rings in another file, and it cannot
// disagree with what is drawn.
function districtRings(svg) {
  if (M.dists) return M.dists;
  M.dists = [];
  for (const p of svg.querySelectorAll('#l-district .dist')) {
    const rings = [];
    for (const sub of (p.getAttribute('d') || '').split('M')) {
      if (!sub.trim()) continue;
      const pts = [];
      for (const q of sub.replace(/Z/g, '').split('L')) {
        const [x, y] = q.trim().split(/\s+/).map(Number);
        if (Number.isFinite(x) && Number.isFinite(y)) pts.push([x, y]);
      }
      if (pts.length > 2) rings.push(pts);
    }
    if (!rings.length) continue;
    // Smallest first, so a sub-district is found before the major one containing it -- "Kabuki" is
    // the useful answer where "Watson" is the one you already knew.
    const area = rings.reduce((a, r) => a + Math.abs(r.reduce((s, q, i) => {
      const n = r[(i + 1) % r.length];
      return s + q[0] * n[1] - n[0] * q[1];
    }, 0) / 2), 0);
    M.dists.push({ el: p, name: p.getAttribute('data-district'),
                   major: p.getAttribute('data-level') === '8', rings, area });
  }
  M.dists.sort((a, b) => a.area - b.area);
  return M.dists;
}

// BOTH, because they answer different questions: the sub-district is where you are, the region is
// what it is part of. Lit together, Kabuki reads as the piece of Watson it is.
function districtAt(svg, sx, sy) {
  const hit = { sub: null, major: null };
  for (const d of districtRings(svg)) {
    let inside = false;
    for (const r of d.rings) {
      for (let i = 0, j = r.length - 1; i < r.length; j = i++) {
        if ((r[i][1] > sy) !== (r[j][1] > sy)
            && sx < r[i][0] + (sy - r[i][1]) / (r[j][1] - r[i][1]) * (r[j][0] - r[i][0])) {
          inside = !inside;
        }
      }
    }
    if (!inside) continue;
    if (d.major) { if (!hit.major) hit.major = d; } else if (!hit.sub) hit.sub = d;
    if (hit.sub && hit.major) break;
  }
  return hit;
}

export function wireMapInput() {
  const stage = $('map-stage');

  stage.addEventListener('wheel', (e) => {
    e.preventDefault();
    // THE CURSOR IN USER UNITS, not as a fraction of the element. The viewBox is letterboxed inside
    // the element, so the element's left edge is not the view's left edge and a rect-derived
    // fraction anchors the zoom to the wrong point -- it drifted worst near the edges.
    const u = clientToUser(M.svg, e.clientX, e.clientY);
    if (!u) return;
    const fx = (u.x - M.view.x) / M.view.w, fy = (u.y - M.view.y) / M.view.h;
    const k = e.deltaY > 0 ? 1.18 : 1 / 1.18;
    const nw = Math.min(M.meta.spanX * 1.5, Math.max(60, M.view.w * k));
    const nh = nw * (M.view.h / M.view.w);
    // Zoom about the cursor, not the centre: anything else feels like the map is fighting you.
    M.view = { x: M.view.x + (M.view.w - nw) * fx, y: M.view.y + (M.view.h - nh) * fy, w: nw, h: nh };
    M.follow = false; $('m-follow').classList.remove('on');
    scheduleView(true);          // zoom changes pin SIZE, so they are rebuilt
  }, { passive: false });

  let drag = null;
  stage.addEventListener('pointerdown', (e) => {
    drag = { x: e.clientX, y: e.clientY, vx: M.view.x, vy: M.view.y };
    stage.setPointerCapture(e.pointerId); stage.classList.add('dragging');
  });
  // HOVER LIGHTS THE DISTRICT UNDER THE CURSOR. Skipped while dragging: a pan is a gesture about
  // the whole map, and flickering a highlight through six districts on the way is noise.
  let lit = { sub: null, major: null };
  const light = (h) => {
    if (h.sub === lit.sub && h.major === lit.major) return;
    if (lit.sub) lit.sub.el.classList.remove('on');
    if (lit.major) lit.major.el.classList.remove('on-major');
    lit = h;
    if (h.sub) h.sub.el.classList.add('on');
    if (h.major) h.major.el.classList.add('on-major');
    // The region on its own where there is no sub-district -- most of Pacifica is exactly that.
    set('m-district', [h.sub && h.sub.name, h.major && h.major.name].filter(Boolean).join(' · '));
  };
  stage.addEventListener('pointermove', (e) => {
    if (!drag && M.svg && M.layers && M.layers.district !== false) {
      const u = clientToUser(M.svg, e.clientX, e.clientY);
      light(u ? districtAt(M.svg, u.x, u.y) : { sub: null, major: null });
    }
    if (!drag) return;
    // ONE scale for both axes, and it is the real one. This used to divide x by the element WIDTH
    // and y by its HEIGHT -- only ever correct on the axis that happens to bind, so a diagonal drag
    // moved the map at full speed vertically and 48% horizontally and skewed away from the cursor.
    const mpp = uupp(M.svg);
    if (!(mpp > 0)) return;
    M.view.x = drag.vx - (e.clientX - drag.x) * mpp;
    M.view.y = drag.vy - (e.clientY - drag.y) * mpp;
    M.follow = false; $('m-follow').classList.remove('on');
    scheduleView(false);         // a pan moves the pins for free; only the viewBox changes
  });
  const end = (e) => { if (drag) { drag = null; stage.classList.remove('dragging'); redraw(); } };
  stage.addEventListener('pointerup', end);
  stage.addEventListener('pointercancel', end);
  stage.addEventListener('pointerleave', () => light({ sub: null, major: null }));
}

const svgEl = (n, attrs) => {
  const e = document.createElementNS('http://www.w3.org/2000/svg', n);
  for (const k in attrs) e.setAttribute(k, attrs[k]);
  return e;
};
