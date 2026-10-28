// map-pins.js — WHAT IS STANDING IN THE CITY RIGHT NOW: V, the bodies around them, and the routes
// the plugin solved. Everything here is drawn from /api/world and nothing here knows how the
// basemap was loaded.
//
// Pins are appended INTO the basemap's own <svg>, so they share its coordinate space and cannot
// drift out of alignment with the roads under them.
'use strict';

import { $, set, svgEl, fmtMs } from '../core/dom.js';
import { S } from '../core/store.js';
import { M, wx2sx, wy2sy } from './map-state.js';
import { centreOn } from './map.js';
import { knownMarkers, clusterMarkers, nearbyRows, label as whoIs, SRC_COLOUR } from './known-layer.js';
// One answer to "how does a label stay readable over a white arterial", shared with the places
// layer. Three sites here had three answers, one of which was `no answer`.
import { chipText, uupp } from './map-marks.js';
// The places half of the search. map-poi.js does not import this file, so there is no cycle.
import { searchPoi, kindColour } from './map-poi.js';
// Streets are the third thing a search can mean. map-streets.js does not import this file.
import { searchStreets, loadStreets, clearStreet, ST } from './map-streets.js';
import { showStreet } from './map.js';
import { drawPolice } from './map-police.js';
import { drawDrive } from './map-drive.js';

// On-screen diameter of a portrait pin, in CSS pixels. Big enough to recognise a face at a glance,
// small enough that a crowded street is still a map rather than a contact sheet.
const FACE_PX = 34;

// The locator's teardrops, in SCREEN pixels, for the reason FACE_PX exists: a size derived from `r`
// is in WORLD units, so at city zoom the whole marker came out about nine pixels tall -- present,
// correct, and far too small to read a face or a name off. These are the only marks on the map that
// answer "who", so they get a size you can actually recognise.
const PIN_PX = 44;

// Two pins closer than this on screen are the same spot as far as a reader is concerned, so they
// collapse into one with a count. Slightly wider than the pin itself: touching circles are already
// unreadable, they do not have to actually overlap.
const CLUSTER_PX = 54;

// How many rows the NEARBY list may hold. The locator can hold hundreds of keys and a list that
// long is not a list -- but the cut has to be SAID, not silent, which is what #near-note is for.
const NEAR_MAX = 40;
// Places are a shorter list on purpose: they are a lookup ("where is the Afterlife"), not a sweep.
const POI_HITS = 20;
// Shorter still: a street is a lookup for one name, and 208 of them would push the people off.
const STREET_HITS = 8;

// A heading between the two halves, so a place is never mistaken for somebody standing there.
function sectionRow(host, text) {
  const h = document.createElement('div');
  h.className = 'near-sec';
  h.textContent = text;
  host.append(h);
}

// V'S OWN MARKER, AND WHICH WAY THEY ARE FACING.
//
// `heading` is a COMPASS BEARING in degrees -- 0 is +Y, and the feed builds it as atan2(fwd.X,
// fwd.Y) (native/src/rtti/Natives_Nearby.cpp, PlayerPose). The SVG mirrors Y, so world +Y is screen
// UP and an SVG rotate(), which is clockwise, takes the bearing unchanged. No sign to get wrong.
//
// THE FIELD IS ABSENT, NOT ZERO, when the forward read refuses -- `headingKnown` in the feed exists
// for exactly that, because 0 is a marker confidently pointing north. So an arrow is drawn only
// when we know; otherwise V stays the diamond, which claims a position and nothing else.
// The SHAPE is decided here, with no DOM, because the thing that fails silently is the sign: V
// pointing east while facing north still looks like a perfectly good map. test_v_marker.mjs turns
// the rotation on the apex and checks where it lands.
export function vMarkerShape(cx, cy, s, heading) {
    if (typeof heading !== 'number' || !isFinite(heading)) {
        return { kind: 'diamond', cx, cy, s, rotate: 45 };
    }
    // A kite with a notched tail, apex forward: at nine pixels a triangle reads as a blob and a
    // plain chevron loses its middle, while the notch keeps a front and a back at any size.
    // Apex at -y, i.e. screen UP, which is world north -- that is what makes rotate = the bearing.
    const pts = [[0, -1.45], [1.0, 1.05], [0, 0.42], [-1.0, 1.05]]
        .map(([ax, ay]) => [cx + ax * s, cy + ay * s]);
    return { kind: 'arrow', cx, cy, s, rotate: heading, points: pts };
}

export function vMarker(cx, cy, s, heading, stale) {
    const sh = vMarkerShape(cx, cy, s, heading);
    const op = stale ? '0.5' : '1';
    if (sh.kind === 'diamond') {
        return svgEl('rect', {
            x: cx - s, y: cy - s, width: s * 2, height: s * 2, fill: '#e264a8',
            transform: `rotate(${sh.rotate} ${cx} ${cy})`, opacity: op,
        });
    }
    return svgEl('polygon', {
        points: sh.points.map(([x, y]) => `${x.toFixed(2)},${y.toFixed(2)}`).join(' '),
        fill: '#e264a8', stroke: '#0b0f16',
        'stroke-width': String(s * 0.22), 'stroke-linejoin': 'round',
        transform: `rotate(${sh.rotate.toFixed(1)} ${cx} ${cy})`, opacity: op,
    });
}

// THE POLICE FORCE (map-police.js): from its own poll (app.js) and on every world redraw, for the zoom.
export function renderPolice() {
  if (!M.police || !M.svg) return;
  const mpp = uupp(M.svg);
  drawPolice(M.police, S.police, mpp, Math.max(2.5, mpp * 4));
}

// THE LAST DRIVE TO's PLAN (map-drive.js): from its own poll (app.js) and on every world redraw, for the zoom.
export function renderDrive() {
  if (!M.drive || !M.svg) return;
  const mpp = uupp(M.svg);
  drawDrive(M.drive, S.drive, mpp, Math.max(2.5, mpp * 4));
}

export function renderWorld() {
  if (!M.pins || !S.world) return;
  const w = S.world;
  const age = w.ageMs == null ? -1 : w.ageMs;
  const stale = age < 0 || age > 3000;

  $('m-age').textContent = !w.has ? 'no feed yet' : (stale ? 'STALE ' + fmtMs(age) : fmtMs(age) + ' ago');
  $('m-age').classList.toggle('stale', stale);

  // Pin geometry is in WORLD units, so a fixed radius would vanish when zoomed out and swallow the
  // city when zoomed in. Scale with the view instead: constant on screen at any zoom.
  // The TRUE scale, not viewBox.width/clientWidth -- the letterbox bug in map-marks.js uupp().
  const mpp = uupp(M.svg);
  const r = Math.max(2.5, mpp * 4);

  M.pins.textContent = '';
  const npcs = Array.isArray(w.npcs) ? w.npcs : [];

  // PEOPLE IN THEIR OWN GROUP, so the `npc` button can hide them without taking V and the routes
  // with them. V is not an NPC and a map with no V on it is not a map -- hiding the whole pins
  // layer would have been one line and the wrong one.
  //
  // CREATED HERE, APPENDED AFTER THE ROUTES. SVG paints in document order, and appending it now
  // would put the route polyline, its endpoint dots and its label ON TOP of every face, ring and
  // name -- the arrival dot sits exactly on the destination, so it covers the pin of whoever is
  // being walked to. "ROUTES FIRST, so pins sit on top of the line" below is the rule.
  const people = svgEl('g', { id: 'ncn-people' });
  people.style.display = M.showNpcs === false ? 'none' : '';

  // ROUTES FIRST, so pins sit on top of the line rather than under it. The plugin solves these --
  // an NPC sets a start and a destination and the router returns the street-following polyline --
  // so drawing one is just plotting what arrived.
  for (const rt of (Array.isArray(w.routes) ? w.routes : [])) {
    const pts = rt.pts || [];
    if (pts.length < 2) continue;
    const d = pts.map((p, i) => (i ? 'L' : 'M') + wx2sx(p[0]).toFixed(1) + ' ' + wy2sy(p[1]).toFixed(1)).join('');
    M.pins.appendChild(svgEl('path', {
      d, fill: 'none', stroke: '#b18ae8', 'stroke-width': Math.max(1.5, mpp * 2.2),
      'stroke-linejoin': 'round', 'stroke-linecap': 'round', opacity: '0.9',
    }));
    // Start and end, google-pin style: a ring you leave from and a solid dot you arrive at.
    const a = pts[0], b = pts[pts.length - 1];
    M.pins.appendChild(svgEl('circle', { cx: wx2sx(a[0]), cy: wy2sy(a[1]), r: r * 1.1,
                                         fill: 'none', stroke: '#b18ae8', 'stroke-width': mpp * 1.6 }));
    M.pins.appendChild(svgEl('circle', { cx: wx2sx(b[0]), cy: wy2sy(b[1]), r: r * 1.2, fill: '#b18ae8' }));
    if (rt.label) {
      M.pins.appendChild(chipText({ x: wx2sx(b[0]) + r * 2, y: wy2sy(b[1]) - r,
                                    fill: '#b18ae8', px: 9, mpp }, rt.label));
    }
  }

  renderPolice();   // its own group, under the pins: kept across this redraw, sized to the zoom here
  renderDrive();

  M.pins.appendChild(people);   // after the routes: see the paint-order note above

  for (const n of npcs) {
    if (typeof n.x !== 'number' || typeof n.y !== 'number') continue;
    const cx = wx2sx(n.x), cy = wy2sy(n.y);
    if (n.known) {
      // A FACE WHEN WE HAVE ONE, a dot when we do not. The index says who has a portrait, so the
      // choice is made without firing a request per pin and collecting 404s for everyone who has
      // none -- and the fallback is the pin that was always there, not an empty hole.
      const hasFace = M.portraits && M.portraits[n.id];
      if (hasFace) {
        // SIZED IN SCREEN PIXELS, not off `r`. r carries a world-unit floor, so at city zoom a face
        // derived from it came out 9 px across -- present, decoded, and far too small to be a face.
        // A portrait is only worth drawing at a size you can recognise, so it gets its own constant
        // and converts to world units through mpp, exactly as the labels do.
        const s = (FACE_PX / 2) * mpp;
        const img = svgEl('image', {
          x: cx - s, y: cy - s, width: s * 2, height: s * 2,
          href: 'api/portrait?id=' + encodeURIComponent(n.id),
          preserveAspectRatio: 'xMidYMid slice',
          opacity: stale ? '0.45' : '1',
        });
        // Circular, and clipped in CSS rather than with a per-pin <clipPath> element: forty pins
        // would otherwise mean forty defs rebuilt on every redraw.
        img.style.clipPath = 'circle(50%)';
        people.appendChild(img);
        // A ring, so a face still reads as a pin against a busy map and stays visible when the
        // portrait is dark.
        people.appendChild(svgEl('circle', {
          cx, cy, r: s, fill: 'none', stroke: '#5cd8e2',
          'stroke-width': Math.max(1, mpp * 1.4), opacity: stale ? '0.45' : '0.9',
        }));
      } else {
        people.appendChild(svgEl('circle', { cx, cy, r, fill: '#5cd8e2', opacity: stale ? '0.45' : '1' }));
      }
      people.appendChild(chipText({
        x: cx + (hasFace ? (FACE_PX / 2 + 4) * mpp : r * 1.8), y: cy + r * 0.6,
        fill: '#8ee7ee', px: 9, mpp, opacity: stale ? 0.45 : 1,
      }, n.name || n.id || ''));
    }
    // ANONYMOUS BODIES ARE NOT DRAWN. They used to render as hollow specks, on the reasoning that a
    // body we can see is a different claim from a person we can name. True, but useless here: a
    // street puts 24 of them within four metres of V, so they stack into one grey smudge under V's
    // own marker and say nothing except "there are people in the city".
    //
    // This map answers WHERE SOMEONE IS, and a crowd body has no "someone" -- no durable id, no
    // memory, gone when the sector unloads. They still count in the NEARBY list and the header
    // total, which is where a population number belongs.
  }

  drawKnown(w, mpp, r, stale, people);


  const p = w.player;
  if (p && typeof p.x === 'number') {
    const cx = wx2sx(p.x), cy = wy2sy(p.y), s = r * 1.5;
    M.pins.appendChild(vMarker(cx, cy, s, p.heading, stale));
    if (M.follow) centreOn(p.x, p.y, Math.min(M.view.w, 600));
  }

  renderNearby(npcs, w);
}

// WHERE THE LOCATOR THINKS PEOPLE ARE -- a different claim from the body pins above, and the only
// one that can speak for somebody who is not loaded. The body layer can only ever draw what is
// streamed in around V; this layer is the whole reason the locator exists.
//
// WHICH rows and WHAT colour live in known-layer.js, with no DOM, so they can be tested. What is
// left here is drawing, which needs a live <svg> and a basemap to mean anything.
// `host` is the group these belong to -- the people layer, so the npc toggle hides the locator's
// beliefs along with the bodies. They are claims about PEOPLE; leaving them behind when the pins go
// would be a map still asserting where everybody is while saying it is not drawing anybody.
function drawKnown(w, mpp, r, stale, host) {
  // WHERE EACH LABEL ENDED UP, so the next one can avoid it. Cluster four characters on one block
  // and their names land on top of each other -- unreadable, and worse, ambiguous: you cannot tell
  // which name belongs to which pin, which is the only thing the label is for.
  //
  // Nudged DOWNWARD in whole line-heights until clear, never sideways: a column of names beside a
  // cluster still reads top-to-bottom, where a scatter does not. When a label is moved, a hairline
  // runs back to its pin so the association survives the move.
  const placed = [];
  const lineH = 15 * mpp;          // screen px, like every other size here

  // The radius is in WORLD units, derived from a screen distance -- so zooming in shrinks it and a
  // cluster splits back into the people it stood for.
  const groups = clusterMarkers(knownMarkers(w.known, w.npcs, M.cast), CLUSTER_PX * mpp);

  for (const k of groups) {
    const cx = wx2sx(k.x), cy = wy2sy(k.y);
    // `schedule` is the faintest rung on purpose -- it is authored, never observed -- but 0.55 over
    // a white road was not "faint", it was gone. Faintness has to survive the ground it lands on.
    const dim = stale ? 0.5 : (k.src === 'schedule' ? 0.8 : 1.0);

    // A ROUND PIN: the face answers WHO, the ring around it answers HOW WE KNOW. Two questions, two
    // channels, neither competing for the same pixels -- which is why the portrait can fill the pin
    // without the rung becoming invisible.
    //
    // It replaced a teardrop. The teardrop said "a belief, not a body" through its shape, but shape
    // is a poor carrier at map scale: at nine pixels it just read as a smudge, and it put the face
    // in a lobe too small to recognise anyone in.
    const rad = (PIN_PX / 2) * mpp;

    // The disc under the portrait. Also the whole pin when there is no face for this character --
    // 24 of 37 have one, so the fallback is common and must not look broken.
    host.appendChild(svgEl('circle', {
      cx, cy, r: rad, fill: k.colour, opacity: String(dim * 0.9),
    }));

    // Same index the body pins use: it says WHO HAS a portrait, so nothing fires a request per pin
    // and collects 404s for everyone who does not.
    if (M.portraits && M.portraits[k.key]) {
      const img = svgEl('image', {
        x: cx - rad, y: cy - rad, width: rad * 2, height: rad * 2,
        href: 'api/portrait?id=' + encodeURIComponent(k.key),
        preserveAspectRatio: 'xMidYMid slice', opacity: String(dim),
      });
      // Clipped in CSS, not with a per-pin <clipPath>: forty pins would mean forty defs rebuilt on
      // every redraw.
      img.style.clipPath = 'circle(50%)';
      host.appendChild(img);
    }

    // THE RING IS THE RUNG, and it sits on top so a portrait cannot swallow it. Thick enough to
    // read the colour at a glance, thin enough not to eat the face.
    host.appendChild(svgEl('circle', {
      cx, cy, r: rad, fill: 'none', stroke: k.colour,
      'stroke-width': Math.max(1.2, PIN_PX * 0.11) * mpp, opacity: String(dim),
    }));

    if (k.isCopy) {
      // A body WE spawned rather than the game's own. A second, tighter ring in the ground colour --
      // it survives a portrait underneath it, which is exactly when "which of the two is this"
      // is the question being asked.
      host.appendChild(svgEl('circle', {
        cx, cy, r: rad * 1.32, fill: 'none', stroke: '#0d1117',
        'stroke-width': mpp * 1.6, opacity: String(dim),
      }));
    }

    // A HALO, because the ground is not a colour we control. Roads are drawn white and the rung
    // colours include a grey and an amber; either on top of a white arterial is invisible, and the
    // name is the half of the pin that says who it is.
    //
    // paint-order:stroke draws the outline UNDER the glyphs, so a fat dark stroke reads as a halo
    // instead of eating the letterforms. Sized in screen px like everything else here.
    // A COUNT, on the pin, when it stands for more than one person. The portrait underneath is the
    // nearest of them -- honest, since that is whose position this is -- and the badge says there
    // are others rather than pretending the pin is one person.
    if (k.count > 1) {
      const bx = cx + rad * 0.72, by = cy - rad * 0.72, br = rad * 0.46;
      host.appendChild(svgEl('circle', {
        cx: bx, cy: by, r: br, fill: '#0b0f16', stroke: k.colour,
        'stroke-width': mpp * 1.6, opacity: String(dim),
      }));
      const n = svgEl('text', {
        x: bx, y: by + br * 0.42, fill: k.colour, 'text-anchor': 'middle',
        'font-size': mpp * 13, 'font-weight': '600', opacity: String(dim),
      });
      n.textContent = String(k.count);
      host.appendChild(n);
    }

    const lx = cx + rad * 1.35;
    let ly = cy + rad * 0.4;
    // Rough, and deliberately so: a real text-metrics pass means measuring every glyph run every
    // redraw. Name length x an average advance is close enough to tell "these two collide" from
    // "these two do not", which is the only question being asked.
    // A cluster is named by its count, not by whichever member happens to be nearest -- printing one
    // name over a pin standing for six is the kind of confident wrong answer this whole subsystem
    // is built to avoid. Zoom in and it becomes the names again.
    const text = k.count > 1 ? `${k.count} people` : whoIs(k);
    // Matches chipText's own sizing (0.62 advance at 12 px, plus a padded end): a chip is wider
    // than the glyphs it holds, and collision measured against the glyphs let two chips overlap.
    const wide = (text.length * 0.62 + 1.0) * 12 * mpp;
    for (let guard = 0; guard < 12; guard++) {
      const hit = placed.some((p) => Math.abs(p.y - ly) < lineH && lx < p.x + p.w && p.x < lx + wide);
      if (!hit) break;
      ly += lineH;
    }
    const moved = ly - (cy + rad * 0.4) > 0.5;
    placed.push({ x: lx, y: ly, w: wide });

    if (moved) {
      host.appendChild(svgEl('line', {
        x1: cx + rad, y1: cy, x2: lx - rad * 0.2, y2: ly - lineH * 0.25,
        stroke: k.colour, 'stroke-width': mpp * 0.9, opacity: String(dim * 0.6),
      }));
    }

    // A <g>, so the title below hangs off the whole chip -- the rect is a hit target where a bare
    // <text> was only hittable on its glyphs.
    const label = chipText({ x: lx, y: ly, fill: k.colour, px: 12, mpp,
                             opacity: stale ? 0.5 : 1 }, text);
    // The names the count stands for, on hover -- so a cluster is inspectable without zooming, and
    // WITH THE IDS, since a clustered pin is otherwise the one mark on this map carrying no id at
    // all. The label says who; the id is what you paste into a query, and neither has to push the
    // other off the map. One per line: six "Name (key)" pairs on one line is not a tooltip.
    if (k.count > 1) {
      const t = svgEl('title', {});
      t.textContent = k.members
        .map((m, i) => (m === k.memberKeys[i] ? m : `${m} (${k.memberKeys[i]})`))
        .join('\n');
      label.appendChild(t);
    } else if (text !== k.key) {
      const t = svgEl('title', {});
      t.textContent = k.key;
      label.appendChild(t);
    }
    host.appendChild(label);
  }
}

export function renderNearby(npcs, w) {
  const known = npcs.filter((n) => n.known);
  // THE POPULATION IS A NUMBER THE FEED SENDS, not the length of a list it ships. The anonymous
  // bodies used to arrive as one row each purely so this could count them -- two RTTI reads and a
  // JSON object per body, per push, for a figure. `crowd` is that count; `npcs` is now the named
  // ones only, which are the only rows anything actually reads.
  const people = typeof w.crowd === 'number' ? w.crowd : npcs.length;
  $('near-count').textContent = String(people);
  $('tab-map-badge').textContent = people ? String(people) : '';
  // THE STATUS TILE MAY NOT EXIST YET. Views mount lazily (app.js), so opening the panel straight
  // on #map leaves the Status markup unbuilt -- and this was a bare $().textContent, which threw
  // there and took the whole NEARBY list down with it, every time, on the tab the list belongs to.
  // set() is the guarded write; the three tile fields go through it.
  set('s-people', String(people));
  set('s-people-known', known.length ? ' / ' + known.length + ' known' : '');
  set('s-feed', w.has ? (w.ageMs < 3000 ? 'live' : 'stale') : 'idle', w.has && w.ageMs < 3000 ? 'ok' : 'warn');

  const host = $('near');
  host.textContent = '';

  // PEOPLE WE CAN NAME, not bodies we can count.
  //
  // This listed `npcs` -- every streamed body -- which on a street is two dozen rows all reading
  // "body / unnamed", one per anonymous crowd member. That is a population figure rendered as a
  // list, and it pushed the people you actually care about off the bottom or out of it entirely:
  // the named cast lives in `known`, which this never read.
  //
  // So it lists `known` and says which RUNG placed each one. A schedule guess and a body seen this
  // frame are both worth showing and must not look alike -- the same rule the map's colours follow.
  // The crowd is still counted in the header, which is where a number belongs.
  //
  // A ROW IS LABELLED WITH A PERSON, NOT A KEY. It used to print the npcId for everybody the body
  // layer had not seen, which for a kept crowd NPC is `anon_1000` -- what we FILE her under, never
  // what she is called.
  //
  // WHICH rows, named HOW, and in what order live in known-layer.js with the rest of the decisions
  // -- naming, filtering and the cut are pure, and the one property that matters (filter BEFORE
  // cut) is invisible in a browser: search after the cut still finds everyone already on screen.
  const q = (M.near || '').trim();
  const { rows, total, matched } = nearbyRows(w.known, npcs, M.cast, q, NEAR_MAX);

  // WHAT IS NOT ON SCREEN, said out loud. The list is cut at NEAR_MAX and it is now also filtered,
  // and neither was visible: the count beside the word NEARBY is the POPULATION (streamed bodies),
  // a different quantity from these rows, so it cannot answer "how much of this am I seeing".
  // PLACES TOO, and only when something is typed: 238 of them with an empty box would bury the
  // people this list is sorted by distance to show. Independent of whether the POI layer is drawn --
  // searching for the Afterlife must find it whether or not `bars` happens to be switched on.
  const places = searchPoi(q, w.player, POI_HITS);
  // STREETS TOO. Typed once, the index is fetched in the background and the next keystroke has it;
  // 91 KB nobody asked for should not be fetched for a list that may only ever show people.
  // Said ONCE, not per keystroke: loadStreets clears its own latch on failure, so every character
  // typed retries. Unsaid, a missing streets.json reads as "no street matches" -- the same note line.
  if (q && !ST.doc && !ST.failed) {
    loadStreets().then(() => renderNearby(npcs, w)).catch((e) => {
      ST.failed = true;
      console.error('[map] streets.json did not load — re-run: python tools/render_map_svg.py --web', e);
    });
  }
  const streets = searchStreets(q, STREET_HITS);
  // Emptying the box puts the highlight away -- it was answering a question nobody is asking now.
  if (!q && ST.name) clearStreet();

  const note = q
    ? `${matched} of ${total} people, ${places.matched} of ${places.total} places, `
      + `${streets.matched} of ${streets.total} streets match "${q}"`
    : (total > rows.length ? `nearest ${rows.length} of ${total}` : '');
  set('near-note', note);
  $('near-note').style.display = note ? '' : 'none';

  $('near-empty').textContent = q
    ? 'no person, place or street matches "' + q + '"'
    : 'open the Map tab in-game to start the feed';
  const anything = rows.length || places.rows.length || streets.rows.length;
  $('near-empty').style.display = anything ? 'none' : '';

  // Headings only when more than one section has rows -- a lone section needs no label, and
  // "PEOPLE" over the ordinary unsearched list would be noise on every load.
  const sections = (rows.length ? 1 : 0) + (places.rows.length ? 1 : 0) + (streets.rows.length ? 1 : 0);
  const headed = q && sections > 1;
  if (headed && rows.length) sectionRow(host, 'PEOPLE');

  for (const k of rows) {
    const row = document.createElement('div');
    row.className = 'near-row';

    const dot = document.createElement('span');
    dot.className = 'dot';
    dot.style.background = SRC_COLOUR[k.src] || '';

    const who = document.createElement('div');
    who.className = 'who';
    const nm = document.createElement('div');
    nm.className = 'nm';
    nm.textContent = k.name || k.key;      // nearbyRows resolved it; '' means nobody has named them
    const rl = document.createElement('div');
    rl.className = 'rl';
    // The rung, plus how stale it is -- "schedule" has no age worth printing, it was never observed.
    rl.textContent = k.src === 'schedule' ? 'authored'
                   : k.src + (k.ageS != null ? ' · ' + Math.round(k.ageS) + 's ago' : '');
    who.append(nm, rl);

    const d = document.createElement('span');
    d.className = 'd';
    d.textContent = k.distM != null ? Math.round(k.distM) + 'm' : '';

    // The id, on hover. The row shows the name now, and the id is still the thing you paste into a
    // memory query -- so it stays reachable without a second column.
    row.title = k.key;
    row.append(dot, who, d);
    row.onclick = () => { M.follow = false; $('m-follow').classList.remove('on'); centreOn(k.x, k.y, 200); renderWorld(); };
    host.append(row);
  }

  if (q && places.rows.length) {
    if (headed) sectionRow(host, 'PLACES');
    for (const p of places.rows) {
      const row = document.createElement('div');
      row.className = 'near-row';

      // A SQUARE swatch, in the kind's own colour -- the same two things that tell a place from a
      // person on the map itself. A round dot here would undo that distinction in the list.
      const dot = document.createElement('span');
      dot.className = 'dot sq';
      dot.style.background = kindColour(p.kind);

      const who = document.createElement('div');
      who.className = 'who';
      const nm = document.createElement('div');
      nm.className = 'nm';
      nm.textContent = p.name;
      const rl = document.createElement('div');
      rl.className = 'rl';
      rl.textContent = p.kind;
      who.append(nm, rl);

      const d = document.createElement('span');
      d.className = 'd';
      d.textContent = p.distM != null ? Math.round(p.distM) + 'm' : '';

      // The bake's category slug, on hover -- the one thing that answers "why is this filed here".
      row.title = p.tag ? `${p.kind} (${p.tag})` : p.kind;
      row.append(dot, who, d);
      row.onclick = () => {
        M.follow = false; $('m-follow').classList.remove('on');
        centreOn(p.x, p.y, 200); renderWorld();
      };
      host.append(row);
    }
  }

  if (q && streets.rows.length) {
    if (headed) sectionRow(host, 'STREETS');
    for (const s of streets.rows) {
      const row = document.createElement('div');
      row.className = 'near-row';

      // A BAR, not a dot: a street is a line on the map and the swatch says which shape to look for.
      const dot = document.createElement('span');
      dot.className = 'dot bar';

      const who = document.createElement('div');
      who.className = 'who';
      const nm = document.createElement('div');
      nm.className = 'nm';
      nm.textContent = s.name;
      const rl = document.createElement('div');
      rl.className = 'rl';
      // Runs, not metres: the index holds no length, and a street named on 22 separate runs is a
      // different thing from one named on a single corner.
      rl.textContent = s.runs === 1 ? 'street' : `street, ${s.runs} runs`;
      who.append(nm, rl);

      row.append(dot, who);
      row.onclick = () => { M.follow = false; $('m-follow').classList.remove('on'); showStreet(s.name); };
      host.append(row);
    }
  }
}
