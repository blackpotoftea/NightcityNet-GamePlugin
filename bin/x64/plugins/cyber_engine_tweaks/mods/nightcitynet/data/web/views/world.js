// world.js — WORLD STATE: what is true in the game right now, as the game reports it.
//
// A GROUP, not a tab. Quest is the first pane; the next is a PANES row plus a
// <div id="ws-pane-KEY">, and test_world_state.mjs holds those two halves against each other.
//
// Not a quest log -- the game has one. This renders the JOIN, so the room goes to where the two
// sources disagree: an amber "?" is we-could-not-ask, a red dashed `missing` is our-hash-means-
// nothing-to-the-game, `children` is what the walk was handed, `unmatched` is the bake gap.
//
// Polling IS the subscription: the DLL sweeps only while somebody asks. See story/QuestState.h.
'use strict';

import { $, set } from '../core/dom.js';
import { getJSON } from '../core/api.js';
import { drawTree } from './tree.js';
import * as Story from './story.js';
import * as Weather from './weather.js';
// The POI bake, through the module that owns it -- one fetch for the whole panel, so the Location
// pane and the map layer cannot hold copies that disagree.
import { loadPoiDoc, invalidatePoiDoc, poiKey } from './map-poi.js';
import { routeHash } from '../core/route.js';

// Adding a pane is a row here plus a <div id="ws-pane-KEY"> in MARKUP. Exported so the test can
// hold the two halves together -- a row with no div is a button that reveals nothing.
export const PANES = [
  { key: 'quest',    label: 'Quest' },
  { key: 'npc',      label: 'NPC' },
  { key: 'location', label: 'Location' },
  { key: 'weather',  label: 'Weather' },
];

export const MARKUP = `
    <div class="ws-strip" id="ws-strip"></div>

    <div class="ws-pane" id="ws-pane-quest">
      <div class="card ws-bar">
        <div class="card-head">
          <span>JOURNAL</span>
          <span class="right" id="q-health"></span>
          <button id="q-refresh" type="button">refresh</button>
        </div>
        <div class="db-body">
          <div class="q-counts" id="q-counts"></div>
          <div class="q-lock" id="q-lock"></div>
          <div class="q-controls">
            <label>group
              <select id="q-group">
                <option value="type">by type</option>
                <option value="giver">by giver</option>
                <option value="">flat</option>
              </select>
            </label>
            <input id="q-search" type="text" placeholder="name, id or giver">
            <span class="q-note" id="q-note"></span>
          </div>
        </div>
      </div>

      <div class="q-split">
        <div class="card side q-list">
          <div class="card-head"><span>QUESTS</span><span class="right" id="q-shown"></span></div>
          <div class="q-rows" id="q-rows"></div>
        </div>

        <div class="card grow q-detail">
          <div class="card-head">
            <span id="q-title">PICK A QUEST</span>
            <span class="right" id="q-detail-state"></span>
          </div>
          <div class="db-body" id="q-detail"></div>
        </div>
      </div>
    </div>

    <div class="ws-pane" id="ws-pane-npc" hidden>
      <div class="card ws-bar">
        <div class="card-head">
          <span>NPC</span>
          <span class="right" id="r-health"></span>
          <button id="r-refresh" type="button">refresh</button>
        </div>
        <div class="db-body">
          <div class="q-controls">
            <input id="r-search" type="text" placeholder="name">
            <span class="q-note" id="r-note"></span>
          </div>
        </div>
      </div>

      <div class="q-split">
        <div class="card side q-list">
          <div class="card-head"><span>PEOPLE</span><span class="right" id="r-shown"></span></div>
          <div class="q-rows" id="r-rows"></div>
        </div>

        <div class="card grow q-detail">
          <div class="card-head">
            <span id="r-title">PICK SOMEBODY</span>
            <span class="right" id="r-degree"></span>
          </div>
          <div class="db-body r-body s-body">
            <div class="s-world" id="s-world"></div>
            <details class="r-graphbox" id="r-graphbox">
              <summary class="r-graphsum">Relationship graph</summary>
              <div class="r-canvas" id="r-canvas">
                <svg id="r-graph" class="r-graph"></svg>
              </div>
              <div class="r-ledger" id="r-ledger">
                <button class="r-toggle" id="r-toggle" type="button" hidden></button>
                <div class="r-detail" id="r-edges" hidden></div>
              </div>
            </details>
          </div>
        </div>
      </div>
    </div>

    <!-- LOCATION: every named place in the POI bake. Same shape as the Quest pane on purpose --
         a filtered list on the left, a detail card on the right -- because the detail card is
         where the wiki-pulled description for a place will land, and a list with nowhere to put
         it would have to be rebuilt to take it. -->
    <div class="ws-pane" id="ws-pane-location" hidden>
      <div class="card ws-bar">
        <div class="card-head">
          <span>PLACES</span>
          <span class="right" id="loc-health"></span>
          <button id="loc-refresh" type="button">refresh</button>
        </div>
        <div class="db-body">
          <div class="q-counts" id="loc-counts"></div>
          <div class="q-controls">
            <label>group
              <select id="loc-group">
                <option value="kind">by kind</option>
                <option value="">flat</option>
              </select>
            </label>
            <label>can enter
              <select id="loc-enter">
                <option value="">any</option>
                <option value="yes">yes</option>
                <option value="no">no</option>
                <option value="unknown">unknown</option>
              </select>
            </label>
            <input id="loc-search" type="text" placeholder="name or kind">
            <span class="q-note" id="loc-note"></span>
          </div>
        </div>
      </div>

      <div class="q-split">
        <div class="card side q-list">
          <div class="card-head"><span>PLACES</span><span class="right" id="loc-shown"></span></div>
          <div class="q-rows" id="loc-rows"></div>
        </div>

        <div class="card grow q-detail">
          <div class="card-head">
            <span id="loc-title">PICK A PLACE</span>
            <!-- The map is the other half of "where is this". Hidden until a place is picked,
                 because a button that does nothing is worse than no button. -->
            <button id="loc-onmap" type="button" hidden>show on map</button>
            <span class="right" id="loc-detail-kind"></span>
          </div>
          <div class="db-body" id="loc-detail"></div>
        </div>
      </div>
    </div>

    <!-- WEATHER: the weather model and its forecast. Its own view (weather.js); this is the host. -->
    <div class="ws-pane" id="ws-pane-weather" hidden>${Weather.MARKUP}
    </div>`;

// `seq` guards against a late detail reply repainting under the wrong quest's name -- the poll
// issues its own, so two overlap in ordinary use. `open` starts EMPTY: 378 rows under nine headings
// is a wall. `busy`/`again` hold the poll to one request at a time without losing a push.
const W = { data: null, detail: null, sel: '', group: 'type', state: '', q: '',
            timer: null, seq: 0, busy: false, again: false, open: new Set(), rev: 0, pane: 'quest',
            lock: undefined };   // the quest content lock; undefined = never answered, null = DLL sent none

// The nine types are not peers -- the spine, side stories, fixer gigs and NCPD jobs are different
// kinds of thing. Ordered by how much of the catalogue each covers.
const TYPE_CLASS = {
  StreetStory:      'qt-gig',      // 90 -- the fixer gigs
  MinorQuest:       'qt-minor',    // 81
  MainQuest:        'qt-main',     // 73 -- the spine
  SideQuest:        'qt-side',     // 46
  Contract:         'qt-ncpd',     // 40 -- NCPD scanner jobs, not gigs
  VehicleQuest:     'qt-vehicle',  // 28
  CyberPsycho:      'qt-psycho',   // 17
  CourierQuest:     'qt-courier',
  CourierSideQuest: 'qt-courier',
};
const typeClass = (t) => TYPE_CLASS[t] || 'qt-other';

// ---------------------------------------------------------------------------------------------
// LOCATION — every named place in the POI bake
// ---------------------------------------------------------------------------------------------
//
// A pane, not a map layer: the map answers "where is this", this answers "what do we know about it"
// -- prose, which needs a detail card. Same file as the map draws, via loadPoiDoc, so they cannot
// disagree. docs/design/world-map-panel.md section 4.2a.
//
// `open` starts empty: 238 rows under eleven headings is a wall, and convenience alone is 142.
const L = { doc: null, sel: '', group: 'kind', q: '', enter: '', loading: false, err: '',
            open: new Set() };

/**
 * The rows this pane shows, grouped, filtered and sorted -- pure, no DOM, like groupRows above.
 *
 * Grouped by KIND, the vocabulary the rest of the system speaks; the loc-table slug would put every
 * bar back under `foodshops`. `enter` names one of three states and never folds `unknown` into
 * either answer -- it is most of the list, because the bake cannot derive it.
 *
 * @param {object|null} doc  web/poi.json as loaded
 * @param {{group?: string, q?: string, enter?: string}} opts  enter: '' | 'yes' | 'no' | 'unknown'
 * @returns {{groups: Array<{key: string, rows: Array}>, shown: number, total: number}}
 */
export function locationRows(doc, { group = 'kind', q = '', enter = '' } = {}) {
  const pts = (doc && Array.isArray(doc.points)) ? doc.points : [];
  const needle = (typeof q === 'string' ? q : '').trim().toLowerCase();

  // Name and kind, never the `t` slug -- a person typing "food" must not get every bar back because
  // the loc table files them under `foodshops`. Same rule as searchPoi in map-poi.js.
  let hits = needle
    ? pts.filter((p) => (p.n && p.n.toLowerCase().includes(needle))
                     || (p.k && p.k.toLowerCase().includes(needle)))
    : pts.slice();

  // A row with no `enter` at all reads as `unknown`: an older bake predates the field, and absent
  // is not a fourth state.
  if (enter) hits = hits.filter((p) => (p.enter || 'unknown') === enter);

  const byName = (a, b) => (a.n || '').localeCompare(b.n || '');
  if (group !== 'kind') return { groups: [{ key: '', rows: hits.sort(byName) }], shown: hits.length, total: pts.length };

  const bucket = new Map();
  for (const p of hits) {
    const k = p.k || 'other';
    if (!bucket.has(k)) bucket.set(k, []);
    bucket.get(k).push(p);
  }
  // Biggest group first, alphabetical inside it. Count order puts `convenience` (142 of 238) at the
  // top, which is honest about what the bake mostly holds rather than hiding it under `b`.
  const groups = [...bucket.entries()]
    .sort((a, b) => b[1].length - a[1].length || a[0].localeCompare(b[0]))
    .map(([key, rows]) => ({ key, rows: rows.sort(byName) }));
  return { groups, shown: hits.length, total: pts.length };
}

// One implementation, owned by the module that owns the doc -- see poiKey's header for why it is
// there and not here. Re-exported under this pane's name so the test reads naturally and there is
// no second rounding rule to drift.
//
// CALL IT AS poiKey INSIDE THIS FILE. `export { x as y }` creates an EXPORT BINDING and no local
// one, so `locationKey(...)` here is a ReferenceError -- and an invisible one: check_js sees the
// name exported, the test imports it and passes, and only the browser throws. It did, and it took
// the whole Location list down while the header counts still rendered.
export { poiKey as locationKey };

/**
 * "Can V go in", worded so the three states cannot be read as two.
 *
 * `unknown` is the common answer and must not render as a blank or a "no" -- the bake can only say
 * "no" for the one kind it measured (convenience stores have no interior of their own), and nothing
 * in the sector dump decides the rest. Printing the measured distance beside it keeps the claim
 * checkable instead of asking the reader to trust the word.
 */
export function enterLabel(p) {
  if (!p) return '';
  const d = typeof p.interiorM === 'number' ? ` · nearest interior ${Math.round(p.interiorM)} m` : '';
  if (p.enter === 'no') return 'no — measured: these have no interior of their own';
  if (p.enter === 'yes') return 'yes' + d;
  return 'unknown — not derivable from the bake, ask the game' + d;
}

export function wire() {
  buildStrip();
  // buildStrip only lights a button. Without this, the day a second pane is added both render
  // stacked until somebody clicks the strip -- invisible with one pane.
  setPane(PANES[0].key);
  $('q-refresh').onclick  = () => load();
  $('q-group').onchange   = () => { W.group = $('q-group').value; renderList(); };
  // The list is already local, so filter on every keystroke; Enter would just be a rule to remember.
  $('q-search').oninput   = () => { W.q = $('q-search').value.trim().toLowerCase(); renderList(); };
  // A refresh that does not re-fetch is a lie, and loadPoiDoc caches for the whole panel -- so the
  // shared copy is dropped, not just this pane's reference to it.
  $('loc-refresh').onclick = () => { L.doc = null; invalidatePoiDoc(); loadLocations(); };
  $('loc-group').onchange  = () => { L.group = $('loc-group').value; renderLocations(); };
  $('loc-search').oninput  = () => { L.q = $('loc-search').value.trim().toLowerCase(); renderLocations(); };
  $('loc-enter').onchange  = () => { L.enter = $('loc-enter').value; renderLocations(); };
  // ACROSS TABS BY ADDRESS, the way `#voices/<key>` already works: the hash is a way in, so this
  // link survives a reload and can be pasted. app.js's route() hands the key to the Map view.
  $('loc-onmap').onclick   = () => {
    const p = selectedPlace();
    if (p) location.hash = routeHash('map', poiKey(p));
  };
  $('r-refresh').onclick  = () => loadRelations();
  $('r-search').oninput   = () => { R.q = $('r-search').value; renderPeople(); };
  // Through renderEgo, not just a `hidden` flip: the ledger and the tree share the card's height,
  // and the tree is measured into what is left.
  $('r-toggle').onclick   = () => { R.open = !R.open; renderEgo(); };
  // CLOSED BY DEFAULT, and a closed <details> measures 0 wide -- so the tree is redrawn at its real
  // width the moment it opens, rather than left at treeGeometry's fallback.
  $('r-graphbox').ontoggle = () => { if ($('r-graphbox').open) renderEgo(); };
  // The world-state section asks the rail to re-root when a fact card's person is clicked.
  Story.wire({ pick: (nid) => pick(nid), onIndex: () => { renderRelHealth(); renderPeople(); },
               onBlock: () => { if (R.sel) renderEgo(); } });
  // Once, not per wire(): the tree is measured into its frame, so a resize needs a re-lay-out.
  // Coalesced to a frame -- a full rebuild is the SVG plus the whole ledger, and a dragged window
  // edge fires this dozens of times a second.
  if (!R.sized && typeof window !== 'undefined' && window.addEventListener) {
    R.sized = true;
    window.addEventListener('resize', () => {
      if (!R.sel || R.raf) return;
      // BOUND: a detached window.requestAnimationFrame throws "Illegal invocation" in Chrome.
      const later = window.requestAnimationFrame
        ? window.requestAnimationFrame.bind(window)
        : (fn) => setTimeout(fn, 16);
      R.raf = later(() => { R.raf = 0; renderEgo(); }) || 1;
    });
  }
}

function buildStrip() {
  const host = $('ws-strip');
  host.textContent = '';
  for (const p of PANES) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'ws-pane-btn' + (p.key === PANES[0].key ? ' active' : '');
    b.dataset.pane = p.key;
    b.textContent = p.label;
    b.onclick = () => setPane(p.key);
    host.append(b);
  }
}

function setPane(key) {
  for (const b of document.querySelectorAll('#ws-strip .ws-pane-btn')) {
    b.classList.toggle('active', b.dataset.pane === key);
  }
  for (const p of PANES) {
    const host = $('ws-pane-' + p.key);
    if (host) host.hidden = (p.key !== key);
  }
  // Fetched on first open, not at boot: the graph is a static file and nobody polls it. On a later
  // open it is re-laid out instead -- the tree is measured, and a hidden pane measures zero.
  if (key === 'npc') {
    if (!R.loaded) loadRelations(); else if (R.sel) renderEgo();
    Story.open();
  }
  // Same rule: fetched on first open, not at boot. poi.json is 36 KB nobody asked for on a panel
  // opened straight onto Quest.
  if (key === 'location' && !L.doc && !L.loading) loadLocations();
  // Polled only while shown: the game builds the forecast only while somebody asks.
  W.pane = key;
  if (key === 'weather') Weather.start(); else Weather.stop();
}

// ---------------------------------------------------------------------------------------------
// location pane
// ---------------------------------------------------------------------------------------------

async function loadLocations() {
  L.loading = true;
  L.err = '';
  renderLocationHealth();
  try {
    L.doc = await loadPoiDoc();
  } catch (e) {
    // NAMED, not swallowed. An empty list and a missing bake look identical, and the fix for the
    // second one is a command -- so say it.
    L.err = String((e && e.message) || e);
    console.error('[world] poi.json did not load — run: python tools/bake_poi_grid.py web', e);
  }
  L.loading = false;
  renderLocationHealth();
  renderLocations();
}

function renderLocationHealth() {
  const n = L.doc && Array.isArray(L.doc.points) ? L.doc.points.length : 0;
  set('loc-health', L.loading ? 'loading…' : (L.err ? 'poi.json: ' + L.err : n + ' places'));
  const el = $('loc-health');
  if (el) el.className = 'right' + (L.err ? ' bad' : '');
}

function renderLocations() {
  const host = $('loc-rows');
  if (!host) return;
  host.textContent = '';

  const { groups, shown, total } = locationRows(L.doc, { group: L.group, q: L.q, enter: L.enter });
  set('loc-shown', total ? `${shown} of ${total}` : '');
  // Both filters named, because two are now stackable and "12 of 238" cannot say which one cut it.
  const said = [L.q && `match "${L.q}"`, L.enter && `can enter: ${L.enter}`].filter(Boolean);
  set('loc-note', said.length ? `${shown} ${said.join(', ')}` : '');

  // The kind tally, so the pane says what the bake holds before you filter it.
  const counts = $('loc-counts');
  if (counts) {
    counts.textContent = '';
    for (const g of (L.doc && Array.isArray(L.doc.kinds) ? L.doc.kinds : [])) {
      const s = document.createElement('span');
      s.className = 'q-count';
      s.textContent = `${g.kind} ${g.count}`;
      // The phrases poi_categories.json resolves to this kind -- the same tooltip the map's legend
      // carries, because it answers the same question: what does a person say to mean this.
      s.title = (g.asked_for_as && g.asked_for_as.length)
        ? 'asked for as: ' + g.asked_for_as.join(', ')
        : 'no category asks for this';
      counts.append(s);
    }
  }

  if (!total) {
    const p = document.createElement('p');
    p.className = 'empty';
    p.textContent = L.err
      ? 'poi.json did not load — run: python tools/bake_poi_grid.py web'
      : (L.loading ? 'loading…' : 'the POI bake is empty');
    host.append(p);
    return;
  }

  // A FILTER FORCES EVERY GROUP OPEN. Typing a name and getting a collapsed heading back is a
  // search that appears to have found nothing -- the Quest pane settled this the same way.
  const forced = !!(L.q || L.enter);

  for (const g of groups) {
    const open = forced || !g.key || L.open.has(g.key);
    if (g.key) {
      const h = document.createElement('div');
      h.className = 'q-group' + (open ? ' open' : '');
      const car = document.createElement('span');
      car.className = 'q-caret';
      car.textContent = open ? '▾' : '▸';
      const n = document.createElement('span');
      n.className = 'q-gname';
      n.textContent = g.key;
      const c = document.createElement('span');
      c.className = 'right';
      c.textContent = String(g.rows.length);
      h.append(car, n, c);
      if (forced) {
        h.title = 'expanded because a filter is active — clear it to collapse';
      } else {
        h.onclick = () => {
          if (L.open.has(g.key)) L.open.delete(g.key); else L.open.add(g.key);
          renderLocations();
        };
      }
      host.append(h);
    }
    if (!open) continue;
    for (const p of g.rows) {
      const key = poiKey(p);
      const row = document.createElement('div');
      row.className = 'q-row' + (key === L.sel ? ' sel' : '');
      const nm = document.createElement('span');
      nm.className = 'q-name';
      nm.textContent = p.n;
      const kd = document.createElement('span');
      kd.className = 'q-id';
      kd.textContent = p.k;
      row.append(nm, kd);
      // ONLY THE TWO REAL ANSWERS GET A BADGE. `unknown` is most of the list, and a badge on every
      // row saying so is noise that makes the two that are known harder to spot -- the absence is
      // the signal. The tooltip says it out loud for anyone who wonders.
      const e = p.enter === 'yes' ? 'yes' : (p.enter === 'no' ? 'no' : '');
      if (e) {
        const b = document.createElement('span');
        b.className = 'loc-enter loc-enter-' + e;
        b.textContent = e === 'yes' ? 'enter' : 'no entry';
        b.title = 'player can enter: ' + e;
        row.append(b);
      } else {
        row.title = 'player can enter: unknown';
      }
      row.onclick = () => { L.sel = key; renderLocations(); renderLocationDetail(); };
      host.append(row);
    }
  }
}

function selectedPlace() {
  const pts = (L.doc && Array.isArray(L.doc.points)) ? L.doc.points : [];
  return pts.find((p) => poiKey(p) === L.sel) || null;
}

function renderLocationDetail() {
  const body = $('loc-detail');
  if (!body) return;
  body.textContent = '';
  const p = selectedPlace();
  set('loc-title', p ? p.n : 'PICK A PLACE');
  set('loc-detail-kind', p ? p.k : '');
  const onMap = $('loc-onmap');
  if (onMap) onMap.hidden = !p;
  if (!p) return;

  const dl = document.createElement('dl');
  dl.className = 'q-facts';
  const fact = (k, v) => {
    const dt = document.createElement('dt'); dt.textContent = k;
    const dd = document.createElement('dd'); dd.textContent = v;
    dl.append(dt, dd);
  };
  fact('kind', p.k);
  // The loc-table category the bake filed it under. Kept visible because it is the only thing that
  // answers "why is this a food row and that one a bar" without reading the bake.
  fact('source category', p.t || '—');
  fact('position', `${Math.round(p.x)}, ${Math.round(p.y)}, ${Math.round(p.z)}`);
  // CAN V GO IN. Three-valued, and "unknown" is the common answer on purpose -- the bake's note
  // records why proximity cannot decide it. The raw distance rides along so the claim is checkable.
  fact('player can enter', enterLabel(p));
  body.append(dl);

  // THE DESCRIPTION. Present for the handful data/places.json already carries; everywhere else this
  // says which of the two reasons it is blank, because "not built" and "built and empty for this
  // one" look identical and only the first is actionable.
  const desc = document.createElement('p');
  if (p.desc) {
    desc.className = 'loc-desc';
    desc.textContent = p.desc;
  } else {
    desc.className = 'empty';
    desc.textContent = 'No description — nothing in places.json names this one, and the wiki pull is not built.';
  }
  body.append(desc);
}

// The pane's own state, for the test: rendering is the half that is visible when it is wrong.
export function setLocationsForTests(doc, sel) { L.doc = doc; L.sel = sel || ''; L.err = ''; L.loading = false; }
export function renderLocationsForTests() { renderLocations(); renderLocationDetail(); }

// ---------------------------------------------------------------------------------------------
// loading
// ---------------------------------------------------------------------------------------------

// The sweep TELLS us (SSE, via app.js -> onServerChange). The timer only holds the DEMAND WINDOW
// open: stop asking and the sweep stops, and then there is no change to be told about. 5 s against
// a 6 s window, answering in a few bytes when the revision matches.
const KEEPALIVE_MS = 5000;

export function startPoll() {
  load();
  if (W.timer === null) W.timer = setInterval(load, KEEPALIVE_MS);
  if (W.pane === 'weather') Weather.start();
}

// Told by the SSE feed that the sweep saw something move. Cheap to be wrong about -- a revision we
// already hold costs one short request -- so the only gate is whether this tab is live at all.
export function onServerChange(revision) {
  if (W.timer === null) return;             // tab is not open; nothing to refresh
  if (revision && revision === W.rev) return;
  load();
}

// Leaving the tab stops the sweep -- asking is the only subscription there is. `busy` is cleared
// with it: an in-flight request we walked away from would otherwise make the next startPoll's
// immediate load() a no-op, and the tab would come back showing stale data until the interval.
export function stopPoll() {
  if (W.timer !== null) { clearInterval(W.timer); W.timer = null; }
  W.busy = false;
  W.again = false;
  Weather.stop();
}

// WHICH failure, not "something went wrong": only a transport failure is the six-connection symptom
// (hazard 10), and asserting that for a 500 sends the reader to the wrong place.
function why(e) {
  if (e && e.status) return `server said ${e.status}: ${e.message}`;
  // A timeout is not a refusal: the request never left the browser, so it points at open tabs.
  if (e && e.timeout) return `${e.message} — too many panel tabs open? (see hazard 10)`;
  return `panel cannot reach the mod (${(e && e.message) || e})`;
}

// A request that never settles is worse than one that fails: the demand window lapses and the sweep
// that emits the push dies with it, silently. Under the keep-alive so each tick gets a clean slot.
const REQUEST_TIMEOUT_MS = 4000;

async function load() {
  // One in flight at a time -- load() chains a second request, and a slow DLL would stack them.
  // A push arriving mid-request is REMEMBERED, not dropped: it is news we do not have, and losing
  // it turns "told" back into "polled" exactly when the sweep is busiest.
  if (W.busy) { W.again = true; return; }
  W.busy = true;
  try {
    await loadInner();
  } finally {
    W.busy = false;
  }
  if (W.again && W.timer !== null) { W.again = false; await load(); }
}

async function loadInner() {
  let got;
  try {
    // Tell the server what we hold: it answers in a few bytes when nothing moved, which is nearly
    // every poll. The DLL was spending 90-131 ms rebuilding an identical payload each time.
    got = await getJSON('api/quests?since=' + (W.rev || 0), { timeoutMs: REQUEST_TIMEOUT_MS });
  } catch (e) {
    // An empty list and a dead server must not look the same -- and neither must a dead server and
    // a server that answered with a fault.
    $('q-note').textContent = why(e);
    // A lock from the last good answer is not current: an old HELD must not sit beside the error.
    W.lock = undefined;
    renderLock();
    return;
  }
  // Cleared on SUCCESS: one dropped request used to leave the red line up for the life of the page,
  // beside numbers that were live again.
  $('q-note').textContent = '';

  // "Still current" is not "empty": the short answer carries no quests or counts, so rendering it
  // as data would blank the pane. Only the age moves.
  // The lock rides on BOTH answers: it moves while the journal does not.
  W.lock = got.contentLock || null;
  renderLock();
  if (got.unchanged) {
    if (W.data) { W.data.ageMs = got.ageMs; renderHealth(); renderList(); }
    if (W.sel) await loadDetail(W.sel);
    return;
  }

  W.data = got;
  W.rev  = got.revision || 0;
  renderHealth();
  renderCounts();
  renderList();
  if (W.sel) await loadDetail(W.sel);
}

async function loadDetail(id) {
  const mine = ++W.seq;
  let got;
  try {
    got = await getJSON('api/quest?id=' + encodeURIComponent(id), { timeoutMs: REQUEST_TIMEOUT_MS });
  } catch (e) {
    // `why` already separates 404, 503 and a transport failure in the text it renders.
    got = { ok: false, error: why(e) };
  }
  // Both checks: `seq` drops a superseded reply, `sel` drops one for a quest no longer open.
  if (mine !== W.seq || id !== W.sel) return;
  W.detail = got;
  renderDetail();
}

// Clicking must not leave the previous quest's prose under the new name while the answer is in
// flight -- npcs.js calls that failure out by name.
function select(id) {
  if (W.sel === id) return;
  W.sel = id;
  W.seq++;               // orphan anything already in flight
  W.detail = null;
  renderList();
  renderDetail();        // draws the loading state, not the last quest
  loadDetail(id);
}

// ---------------------------------------------------------------------------------------------
// rendering
// ---------------------------------------------------------------------------------------------

// The three things that make the whole pane meaningless if they are false, said out loud rather
// than left to be inferred from an empty list.
function renderHealth() {
  const d = W.data;
  const bits = [];
  const cat = (d && d.catalog) || {};
  bits.push(cat.ok ? `${cat.count} baked` : `NO CATALOG${cat.error ? ' — ' + cat.error : ''}`);
  bits.push(d && d.reader ? 'reader ok' : 'NO READER — the DLL cannot ask the journal');
  if (d && d.pending) bits.push('waiting for the first sweep');
  else if (d && typeof d.ageMs === 'number' && d.ageMs >= 0) bits.push(`swept ${Math.round(d.ageMs / 1000)}s ago`);
  const t = (d && d.tracked) || {};
  // BOTH IDS. The journal tracks an OBJECTIVE; the quest is climbed to. Showing only one would be
  // showing a leaf id nobody can match against the list beside it.
  if (t.quest || t.objective) bits.push(`tracking ${t.quest || '?'} / ${t.objective || '?'}`);
  $('q-health').textContent = bits.join('  ·  ');
}

// The quest content lock (docs/design/quest-content-lock.md): who holds it, and whether that is the
// main story. "not read yet" and "free" are different answers, so they never render alike.
export function lockLine(lock) {
  if (lock === undefined) return '';
  if (lock === null) return 'content lock: not reported (older DLL)';
  if (!lock.known) return 'content lock: not read yet';
  if (!lock.locked) return 'content lock: free';
  const who = (lock.held || []).map((h) => {
    const name = h.name || '(no name)';
    const quests = (h.quests || []).join(', ');
    return `${name} (${h.kind}${quests ? ': ' + quests : ''})`;
  });
  return `content lock: HELD by ${who.join(', ')}  ·  owner ${lock.owner}${lock.unknown ? ' (unknown)' : ''}`;
}

// The quests holding the lock right now -- the rows that get a mark in the list.
export function heldQuestIds(lock) {
  const ids = new Set();
  if (!lock || !lock.known) return ids;
  for (const h of lock.held || []) for (const q of h.quests || []) ids.add(q);
  return ids;
}

function renderLock() {
  const el = $('q-lock');
  el.textContent = lockLine(W.lock);
  el.classList.toggle('held', !!(W.lock && W.lock.locked));
}

const COUNTS = ['active', 'succeeded', 'failed', 'inactive', 'undefined', 'missing', 'unknown'];

function renderCounts() {
  const host = $('q-counts');
  host.textContent = '';
  const c = (W.data && W.data.counts) || {};
  for (const k of COUNTS) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'q-chip q-' + k + (W.state === k ? ' on' : '');
    // A count the server did not send is NOT zero. `|| 0` fails in the reassuring direction: seven
    // chips reading "missing 0" is a healthy-looking pane asserting nothing is wrong.
    const n = c[k];
    b.textContent = `${k} ${Number.isFinite(Number(n)) && n != null ? Number(n) : '—'}`;
    // A chip is a FILTER, and clicking the lit one clears it -- there is no separate "all" button
    // to hunt for.
    b.onclick = () => { W.state = (W.state === k) ? '' : k; renderCounts(); renderList(); };
    host.append(b);
  }
}

// PURE, and exported for the same reason status.js exports eventBody: this is where a filter and a
// grouping decision actually happen, and asserting it through the DOM would be asserting the shim.
//
// BY TYPE, groups come back BIGGEST FIRST -- seven buckets are all on screen at once, so ordering
// them by weight costs nobody a lookup. BY GIVER they come back ALPHABETICAL: 81 names ordered by
// quest count is an order you cannot scan for the one person you came to find.
// ONE SPELLING, read by the bucket key and by the sort that pins it last. Two copies of it is how
// the pin silently stops firing.
const NO_GIVER = '(no giver)';

export function groupRows(quests, { group = 'type', state = '', q = '' } = {}) {
  const needle = q.trim().toLowerCase();
  const shown = (quests || []).filter((row) => {
    if (state && row.state !== state) return false;
    if (!needle) return true;
    return (row.name || '').toLowerCase().includes(needle) ||
           (row.id || '').toLowerCase().includes(needle) ||
           (row.giver || '').toLowerCase().includes(needle);
  });
  const keyOf = (row) => {
    // A MISSING GIVER IS A BUCKET, not a blank heading. 65 of 378 have none -- mostly vehicle
    // quests -- and dropping them from a grouped view would quietly shrink the denominator.
    if (group === 'type')  return row.type || '(no type)';
    if (group === 'giver') return row.giver || NO_GIVER;
    return '';
  };
  const groups = new Map();
  for (const row of shown) {
    const k = keyOf(row);
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k).push(row);
  }
  return [...groups.entries()].sort((a, b) => {
    if (group === 'giver') {
      // '(no giver)' is a bucket, not a name, so it is pinned last rather than sorted under '('.
      if ((a[0] === NO_GIVER) !== (b[0] === NO_GIVER)) return a[0] === NO_GIVER ? 1 : -1;
      return String(a[0]).localeCompare(String(b[0]));
    }
    return b[1].length - a[1].length || String(a[0]).localeCompare(String(b[0]));
  });
}

// Rebuilding 378 rows clamps the container's scrollTop to 0, so the rebuild is skipped when nothing
// rendered has changed. Covers the CONTROLS too: a group change alters output without touching data.
function listSignature(all) {
  // `!!W.data` is load-bearing: without it a control touched before the first answer renders
  // "loading…", and an EMPTY answer arriving after has the same signature, so the pane keeps
  // claiming to load beside a health line that already says NO CATALOG.
  let sig = [!!W.data, W.group, W.state, W.q, W.sel, all.length,
             [...W.open].sort().join(','), [...heldQuestIds(W.lock)].sort().join(',')].join('|');
  for (const q of all) sig += `|${q.id}:${q.state}:${q.known}`;
  return sig;
}

// A search must not land on a wall of closed headings, so a filter forces every surviving group
// open. Clearing it returns to whatever was opened by hand.
function isOpen(name) {
  if (name === '') return true;                 // flat mode has no headings to collapse
  if (W.q || W.state) return true;              // a filter is doing the narrowing
  return W.open.has(name);
}
let lastListSig = null;

function renderList() {
  const host = $('q-rows');
  const all = (W.data && W.data.quests) || [];
  const sig = listSignature(all);
  if (sig === lastListSig) return;
  lastListSig = sig;

  // A real change still rebuilds, and that still clamps the scroll -- so restore it.
  const at = host.scrollTop || 0;
  host.textContent = '';
  const ordered = groupRows(all, { group: W.group, state: W.state, q: W.q });
  let count = 0;
  for (const [, rows] of ordered) count += rows.length;
  $('q-shown').textContent = `${count} / ${all.length}`;

  for (const [name, rows] of ordered) {
    const open = isOpen(name);
    if (name !== '') host.append(groupHeader(name, rows, open));
    if (!open) continue;
    rows.sort((a, b) => String(a.name).localeCompare(String(b.name)));
    for (const q of rows) host.append(rowOf(q));
  }
  if (count === 0) {
    const e = document.createElement('div');
    e.className = 'q-empty';
    e.textContent = W.data ? 'nothing matches' : 'loading…';
    host.append(e);
  }
  host.scrollTop = at;
}

// `unknown` is the only state that is not an answer about V, so it reads as "?" and cannot be
// skimmed as a real one. `missing` IS a word: the journal answered, and it indicts OUR data.
export function pillLabel(state, known) {
  return pillState(state, known) === 'unknown' ? '?' : state;
}

// The colour and the text come from ONE decision. They did not: a row we could not ask about whose
// last state was `succeeded` rendered as a GREEN "?" -- an un-answer in the colour of an answer.
export function pillState(state, known) {
  return known === false ? 'unknown' : state;
}

function pill(state, known) {
  const s = document.createElement('span');
  const shown = pillState(state, known);
  s.className = 'q-pill q-' + shown;
  s.textContent = pillLabel(state, known);
  // The tooltip is the only place the un-trusted claim survives, and it says so rather than
  // presenting it as the answer.
  s.title = shown === 'unknown' && state !== 'unknown' ? `could not ask — last read "${state}"` : state;
  return s;
}

// A clickable heading; grouping by type also gives it that type's colour, so the closed list is the
// legend.
function groupHeader(name, rows, open) {
  const h = document.createElement('div');
  h.className = 'q-group' + (W.group === 'type' ? ' ' + typeClass(name) : '') + (open ? ' open' : '');
  const car = document.createElement('span'); car.className = 'q-caret'; car.textContent = open ? '▾' : '▸';
  const n   = document.createElement('span'); n.className = 'q-gname'; n.textContent = name;
  const c   = document.createElement('span'); c.className = 'right'; c.textContent = String(rows.length);
  h.append(car, n, c);
  // A filter forces every group open, so a click here would do nothing visible and then surprise
  // the reader when they cleared the search.
  if (W.q || W.state) {
    h.title = 'expanded because a filter is active — clear it to collapse';
    return h;
  }
  h.onclick = () => {
    if (W.open.has(name)) W.open.delete(name); else W.open.add(name);
    renderList();
  };
  return h;
}

function rowOf(q) {
  const r = document.createElement('div');
  // The colour rides on the row as a left edge. Grouping by GIVER is where that earns its place:
  // Regina's rows mix gigs and cyberpsychos.
  r.className = 'q-row ' + typeClass(q.type) + (W.sel === q.id ? ' sel' : '');
  r.append(pill(q.state, q.known));

  const mid = document.createElement('div');
  mid.className = 'q-mid';
  const n = document.createElement('div'); n.className = 'q-name'; n.textContent = q.name || q.id;
  const s = document.createElement('div'); s.className = 'q-sub';
  const sub = [];
  if (W.group !== 'type'  && q.type)  sub.push(q.type);
  if (W.group !== 'giver' && q.giver) sub.push(q.giver);
  if (q.major) sub.push(q.major);
  s.textContent = sub.join(' · ');
  mid.append(n, s);
  r.append(mid);

  if (heldQuestIds(W.lock).has(q.id)) {
    const m = document.createElement('div');
    m.className = 'q-lockmark';
    m.textContent = 'LOCK';
    m.title = 'holds the quest content lock right now';
    r.append(m);
  }

  const cnt = document.createElement('div');
  cnt.className = 'q-count';
  cnt.textContent = q.optional ? `${q.objectives} (${q.optional}★)` : String(q.objectives);
  cnt.title = q.optional ? `${q.objectives} objectives, ${q.optional} optional` : `${q.objectives} objectives`;
  r.append(cnt);

  r.onclick = () => select(q.id);
  return r;
}

// A quest's lock names, each marked held now / free / ? (not read yet).
export function questLocksText(locks) {
  return (locks || []).map((l) => `${l.name} (${l.held === true ? 'HELD now' : l.held === false ? 'free' : '?'})`).join(', ');
}

function kv(host, k, v) {
  if (v === '' || v === undefined || v === null) return;
  const row = document.createElement('div');
  row.className = 'q-kv';
  const a = document.createElement('span'); a.className = 'q-k'; a.textContent = k;
  const b = document.createElement('span'); b.className = 'q-v'; b.textContent = String(v);
  row.append(a, b);
  host.append(row);
}

// TEST SEAMS. Nothing in the app calls them. The detail pane draws the three signals that only
// exist to be FOUND -- `unmatched`, `children`, `why` -- and dropping one would look healthy.
export function renderDetailForTests(d) { W.detail = d; renderDetail(); }

// Runs the same three renderers load() does; a seam calling only renderList would leave the health
// line and the counts untested while looking covered.
export function renderListForTests(data) {
  W.data = data;
  renderHealth();
  renderCounts();
  renderList();
}

// The controls, which are otherwise only reachable through DOM events the shim does not raise.
export function setFilterForTests(f) {
  if (f.group !== undefined) W.group = f.group;
  if (f.state !== undefined) W.state = f.state;
  if (f.q !== undefined) W.q = f.q;
}

// Back to a fresh view, so one case's expanded groups cannot answer the next one's question.
export function resetForTests() {
  W.open.clear();
  W.data = null;
  W.group = 'type'; W.state = ''; W.q = ''; W.sel = ''; W.detail = null; W.busy = false; W.rev = 0;
  lastListSig = null; lastDetailSig = null;
}

// `ageMs` is deliberately NOT in it: it moves every poll and nothing renders it, so including it
// would rebuild the pane constantly and collapse any selection in the journalPath / hash rows.
function detailSignature(d) {
  if (!d) return 'none:' + W.sel;
  let sig = `${d.id}${d.ok}${d.state}${d.known}${d.pending}${d.children}${d.why}${d.error || ''}`;
  for (const o of d.objectives || []) sig += `${o.id}${o.phase}${o.state}${o.known}${o.desc}${o.baked}${o.counter && o.counter.cur}`;
  for (const u of d.unmatched || []) sig += `u${u.id}${u.phase}${u.state}`;
  for (const l of d.locks || []) sig += `l${l.name}${l.held}`;
  return sig;
}
let lastDetailSig = null;

function renderDetail() {
  const sig = detailSignature(W.detail);
  if (sig === lastDetailSig) return;
  lastDetailSig = sig;

  const host = $('q-detail');
  host.textContent = '';
  const d = W.detail;
  if (!d) {
    // Selected-but-unanswered is LOADING; no selection is an empty pane. Rendering both the same
    // made a slow reply look like a click that never registered.
    $('q-title').textContent = W.sel ? W.sel : 'PICK A QUEST';
    $('q-detail-state').textContent = '';
    if (W.sel) {
      const e = document.createElement('div');
      e.className = 'q-empty';
      e.textContent = 'loading…';
      host.append(e);
    }
    return;
  }
  if (!d.ok) {
    $('q-title').textContent = 'NOT AVAILABLE';
    $('q-detail-state').textContent = '';
    const e = document.createElement('div'); e.className = 'q-empty';
    e.textContent = d.error || 'no answer';
    host.append(e);
    return;
  }
  $('q-title').textContent = d.name || d.id;
  $('q-detail-state').textContent = d.known === false ? '?' : d.state;

  kv(host, 'id', d.id);
  kv(host, 'type', d.type);
  kv(host, 'giver', d.giver);
  kv(host, 'where', [d.major, d.district].filter(Boolean).join(' · '));
  kv(host, 'journal', d.journalPath);
  kv(host, 'hash', d.journalHash);
  kv(host, 'finished fact', d.finishedFact);
  if (d.startsAutomatically) kv(host, 'starts', 'automatically — nobody gives it');
  if ((d.locks || []).length) kv(host, 'content locks', questLocksText(d.locks));

  if (d.description) {
    const p = document.createElement('div');
    p.className = 'q-desc';
    p.textContent = d.description;
    host.append(p);
  }

  // THE WALK'S OWN DENOMINATOR. `children` 0 means the journal handed us nothing; a healthy count
  // with every objective unknown means we reached them and could not place them. Those are
  // different faults and the payload is the only place they are distinguishable.
  const head = document.createElement('div');
  head.className = 'q-objhead';
  const phases = (d.phases || []).length;
  const bits = [`${(d.objectives || []).length} objectives`, `${phases} phase${phases === 1 ? '' : 's'}`];
  if (d.pending) bits.push('waiting for the tick');
  if (d.why) bits.push(d.why);
  if (typeof d.children === 'number' && d.children >= 0) bits.push(`journal returned ${d.children} children`);
  head.textContent = bits.join('  ·  ');
  host.append(head);

  for (const o of d.objectives || []) {
    const r = document.createElement('div');
    r.className = 'q-obj';
    r.append(pill(o.state, o.known));
    const mid = document.createElement('div');
    mid.className = 'q-mid';
    const t = document.createElement('div'); t.className = 'q-name';
    t.textContent = (o.optional ? '★ ' : '') + (o.desc || o.id);
    const s = document.createElement('div'); s.className = 'q-sub';
    const sub = [o.id];
    if (o.phase) sub.push(o.phase);
    if (o.counter && o.counter.has) sub.push(`${o.counter.cur} / ${o.counter.total}`);
    // A bake gap, drawn where it sits (quest-objectives-live.md §3.3).
    if (o.baked === false) sub.push('not in our bake');
    if (o.descFrom === 'none') sub.push('no text');
    s.textContent = sub.join(' · ');
    mid.append(t, s);
    r.append(mid);
    host.append(r);
  }

  // Never dropped. `why` says which: an unbaked row is drawn above; a collision loser shares its winner's key,
  // so only `why` can tell it apart. A row with no `why` predates the field and is drawn.
  const unbaked = (d.unmatched || []).filter(u => u.why === 'unbaked').length;
  const lost = (d.unmatched || []).filter(u => u.why !== 'unbaked');
  if (unbaked || lost.length) {
    const h = document.createElement('div');
    h.className = 'q-group q-bad';
    h.textContent = `${unbaked} the journal returned that we never baked` +
      (lost.length ? ` — ${lost.length} lost to a duplicate id:` : '');
    host.append(h);
    for (const u of lost) {
      const r = document.createElement('div');
      r.className = 'q-obj';
      // `u.known`, not a hardcoded true: hardcoding ignores the field the day it is added.
      r.append(pill(u.state, u.known));
      const mid = document.createElement('div');
      mid.className = 'q-mid';
      const t = document.createElement('div'); t.className = 'q-name';
      // The server ships `optional` here too; dropping it reads an optional row as mandatory.
      t.textContent = (u.optional ? '★ ' : '') + u.id;
      const s = document.createElement('div'); s.className = 'q-sub'; s.textContent = u.phase || '';
      mid.append(t, s);
      r.append(mid);
      host.append(r);
    }
  }
}

// ---------------------------------------------------------------------------------------------
// NPC pane — the authored NPC<->NPC graph, one person at a time
// ---------------------------------------------------------------------------------------------
//
// AN EGO GRAPH, not a layout of all ~148. A force-directed whole-graph view needs a library the
// panel cannot have (vendored only, no CDN) and would be unreadable anyway; "show me this person's
// relationships" wants them on a ring around the one you picked.
//
// DIRECTION IS DRAWN. 97 pairs carry both directions and 4 DISAGREE -- kerry->johnny is romance
// while the reverse reads friend -- so an edge is two arrowheads, not one line, and the list below
// spells both out with their own notes.

// `open` is the ledger. CLOSED by default: the tree is the answer and the notes are the citation,
// and collapsed they hand their height back to it.
const R = { data: null, sel: '', q: '', loaded: false, reveal: false, sized: false, open: false,
            busy: false, raf: 0, names: new Map() };

// TEST SEAMS. Nothing in the app calls them.
export function setRelationsForTests(d, sel) {
  R.data = d; R.loaded = true; R.sel = sel || ''; indexNames();
}
// The same three renderers loadRelations runs: a seam that skipped the health line would leave the
// one place `unnamed` is ever reported untested while looking covered.
export function renderRelationsForTests() { renderRelHealth(); renderPeople(); renderEgo(); }

const REL_CLASS = {
  romance: 'rt-romance', family: 'rt-family', best_friend: 'rt-best', friend: 'rt-friend',
  crew: 'rt-crew', enemy: 'rt-enemy', none: 'rt-none',
};
const relClass = (t) => REL_CLASS[t] || 'rt-other';

// The file's keys are squashed past reading (`judylvarez` has lost the Á), so the route joins the
// cast onto them. Nothing is reconstructed here: a node the cast could not name keeps its key, and
// `named` says which it is so the two never look alike.
// The story index names the people who have a block but no graph edge.
const label = (id) => R.names.get(id) || Story.nameOf(id) || id;
const named = (id) => !!(R.names.get(id) || Story.nameOf(id));

async function loadRelations() {
  // The only unguarded request in this file used to be here: two pane switches or two refresh
  // clicks inside one round trip each took one of the browser's six connections (hazard 10).
  if (R.busy) return;
  R.busy = true;
  try {
    R.data = await getJSON('api/relations', { timeoutMs: REQUEST_TIMEOUT_MS });
    R.loaded = true;
    indexNames();
    $('r-note').textContent = '';
  } catch (e) {
    $('r-note').textContent = why(e);
    renderRelHealth();
    return;
  } finally {
    R.busy = false;
  }
  renderRelHealth();
  renderPeople();
  if (R.sel) renderEgo();
}

// `name` is "" for a node the cast could not name -- an empty string, never the key echoed back, so
// this can count them.
function indexNames() {
  R.names = new Map();
  for (const n of (R.data && R.data.nodes) || []) {
    if (n && n.id && n.name) R.names.set(n.id, n.name);
  }
}

function renderRelHealth() {
  const d = R.data || {};
  const all = (d.nodes || []).length;
  const bits = [];
  const story = Story.healthText();
  if (story) bits.push(story);
  bits.push(d.reader ? `${(d.edges || []).length} edges` : 'NO GRAPH — rel_types.json did not load');
  bits.push(`${all} people`);
  // A KEY IS NOT A NAME, and this pane is the only place that mismatch is visible: the graph's
  // `dexterdeshawn` is the cast's `Dex`, so it is a disagreement to fix, not a lookup to retry.
  const anon = all - R.names.size;
  if (anon > 0) bits.push(`${anon} unnamed`);
  $('r-health').textContent = bits.join('  ·  ');
}

// Everyone in the graph, by how many PEOPLE they are connected to -- not how many edges, which
// counts a mutual pair twice. Both halves are authored separately, so 97 pairs carry two edges and
// counting them made 92 of 150 rows disagree with the "N people" the tree puts beside them.
export function peopleRows() {
  const near = new Map();
  const seen = (id) => near.get(id) || near.set(id, new Set()).get(id);
  for (const e of (R.data && R.data.edges) || []) {
    seen(e.from).add(e.to);
    seen(e.to).add(e.from);
  }
  // GRAPH PEOPLE AND STORY PEOPLE, joined on the relation graph's own key: somebody with a
  // world_state block and no authored pair is still somebody.
  for (const nid of Story.people()) seen(nid);
  const q = R.q.trim().toLowerCase();
  // Search BOTH spellings: you type "judy", the file says `judylvarez`, the card says Judy Álvarez.
  const hit = (id) => !q || id.includes(q) || label(id).toLowerCase().includes(q);
  const rows = [...near.entries()]
      .map(([id, s]) => [id, s.size])
      .filter(([id]) => hit(id))
      .sort((a, b) => b[1] - a[1] || label(a[0]).localeCompare(label(b[0])));
  // The world block is nobody's, so it is pinned rather than ranked.
  const w = rows.findIndex(([id]) => id === Story.WORLD);
  if (w > 0) rows.unshift(rows.splice(w, 1)[0]);
  return rows;
}

// Re-root on somebody. Both the rail and the tree's leaves come through here, so walking the graph
// and picking from the list end in the same state.
function pick(id) {
  if (!id || id === R.sel) return;
  R.sel = id;
  // The rail has to agree with the tree: a filter that hides who you just clicked leaves the
  // selection nowhere on screen.
  if (R.q && !id.toLowerCase().includes(R.q.trim().toLowerCase())) {
    R.q = '';
    const box = $('r-search');
    if (box) box.value = '';
  }
  R.reveal = true;
  renderPeople();
  renderEgo();
  Story.show(id);
}

function renderPeople() {
  const host = $('r-rows');
  const rows = peopleRows();
  $('r-shown').textContent = `${rows.length} / ${((R.data && R.data.nodes) || []).length}`;
  const at = host.scrollTop || 0;
  host.textContent = '';
  for (const [id, n] of rows) {
    const r = document.createElement('div');
    r.className = 'q-row' + (R.sel === id ? ' sel' : '');
    const mid = document.createElement('div');
    mid.className = 'q-mid';
    const nm = document.createElement('div');
    // A raw key is shown AS a key, so it reads as the data gap it is rather than a stylised name.
    nm.className = 'q-name' + (named(id) ? '' : ' r-unnamed');
    nm.textContent = label(id);
    if (!named(id)) nm.title = 'no cast entry for this key';
    mid.append(nm);
    const c = document.createElement('div'); c.className = 'q-count'; c.textContent = String(n);
    r.append(mid, c);
    r.onclick = () => pick(id);
    host.append(r);
  }
  if (!rows.length) {
    const e = document.createElement('div');
    e.className = 'q-empty';
    e.textContent = R.loaded ? 'nobody matches' : 'loading…';
    host.append(e);
  }
  host.scrollTop = at;
  if (R.reveal) { R.reveal = false; revealSelected(host, rows); }
}

// ~148 people, so somebody picked in the tree is usually scrolled out of the rail -- without this
// the click looks like it did nothing over there.
function revealSelected(host, rows) {
  const i = rows.findIndex(([id]) => id === R.sel);
  const view = host.clientHeight || 0;
  if (i < 0 || !view) return;
  const rowH = (host.childNodes[i] && host.childNodes[i].offsetHeight) || 24;
  const top = i * rowH;
  if (top < host.scrollTop || top + rowH > host.scrollTop + view) {
    host.scrollTop = Math.max(0, top - (view - rowH) / 2);
  }
}

// Both directions for one neighbour, either possibly absent. Exported: the direction rule is
// what this pane exists to show, and asserting it through the SVG would assert the shim.
export function edgesFor(id) {
  const out = new Map();
  for (const e of (R.data && R.data.edges) || []) {
    if (e.from === id) {
      const o = out.get(e.to) || { who: e.to };
      o.out = e; out.set(e.to, o);
    } else if (e.to === id) {
      const o = out.get(e.from) || { who: e.from };
      o.in = e; out.set(e.from, o);
    }
  }
  return [...out.values()].sort((a, b) => a.who.localeCompare(b.who));
}

// Groups in closeness order, not by size: the vocabulary has an order and a reader scanning for
// "who is she close to" should not have to find it.
export const REL_ORDER = ['romance', 'family', 'best_friend', 'friend', 'crew', 'enemy', 'none'];

// A pair grouped by what the SELECTED person is to them. Falls back to the incoming type when only
// the other direction was written -- a one-way row still belongs somewhere.
export function groupOf(n) {
  return (n.out && n.out.type) || (n.in && n.in.type) || 'none';
}

// LEFT TO RIGHT: the selected person, the relation types, then the people -- drawn by tree.js.
function renderEgo() {
  const g = $('r-graph');
  const list = $('r-edges');
  g.textContent = '';
  list.textContent = '';
  if (!R.sel) {
    $('r-title').textContent = 'PICK SOMEBODY';
    $('r-degree').textContent = '';
    // Nothing to expand, and nothing should be reserving height for it either.
    $('r-toggle').hidden = true;
    $('r-edges').hidden = true;
    $('r-ledger').classList.toggle('open', false);
    return;
  }

  const nb = edgesFor(R.sel);
  $('r-title').textContent = label(R.sel);
  $('r-degree').textContent = `${nb.length} ${nb.length === 1 ? 'person' : 'people'}`;

  const byType = new Map();
  for (const n of nb) {
    const t = groupOf(n);
    if (!byType.has(t)) byType.set(t, []);
    byType.get(t).push(n);
  }
  // A type the vocabulary does not list still gets a branch. Dropping it drew a tree that
  // contradicted the count in the header, with nothing on screen saying why.
  const extra = [...byType.keys()].filter((t) => !REL_ORDER.includes(t)).sort();
  const order = [...REL_ORDER.slice(0, -1), ...extra, 'none'];
  const groups = order.filter((t) => byType.has(t)).map((t) => ({ type: t, rows: byType.get(t) }));

  // THE LEDGER FIRST, because the tree is measured into whatever height is left over.
  for (const grp of groups) {
    const head = document.createElement('div');
    head.className = 'r-group ' + relClass(grp.type);
    head.textContent = `${grp.type}  ${grp.rows.length}`;
    list.append(head);
    for (const n of grp.rows) list.append(pairRow(n));
  }
  showLedger();

  // A leaf is a door into that person's own tree.
  drawTree(g, $('r-canvas'), {
    root: label(R.sel),
    groups: groups.map((grp) => ({
      label: grp.type.toUpperCase(),
      cls: relClass(grp.type),
      rows: grp.rows.map((n) => ({ id: n.who, label: label(n.who), named: named(n.who),
                                   onClick: () => pick(n.who) })),
    })),
  });
}

// The rows are built either way -- at most 41 of them -- so opening is a `hidden` flip and not a
// second code path that could disagree with the tree.
function showLedger() {
  $('r-edges').hidden = !R.open;
  // The FRAME must not depend on how much is in the ledger: sizing it to content made the tree box
  // move between a person with 2 relationships and one with 24, which is the whole complaint.
  $('r-ledger').classList.toggle('open', R.open);
  const btn = $('r-toggle');
  btn.hidden = false;
  // The count is already in the card head; this says what is behind the chevron, not how much.
  btn.textContent = `${R.open ? '▾' : '▸'}  DETAIL — every note, both directions`;
}

// ONE ROW PER PERSON, both directions side by side. Two rows hid the asymmetries: 4 of 97 pairs
// disagree, and that is the thing worth seeing, so it gets a named flag rather than being inferred.
function pairRow(n) {
  const row = document.createElement('div');
  row.className = 'r-pair';

  const oneway = !n.out || !n.in;
  const asym = !oneway && n.out.type !== n.in.type;
  const head = document.createElement('div');
  head.className = 'r-pairhead';
  const who = document.createElement('span');
  who.className = 'q-name' + (named(n.who) ? '' : ' r-unnamed');
  who.textContent = label(n.who);
  const flag = document.createElement('span');
  flag.className = 'r-flag' + (asym ? ' asym' : '');
  flag.textContent = oneway ? '→ one-way' : asym ? '⇄ asymmetric' : '⇄ mutual';
  head.append(who, flag);
  // Up to the authored ladder for this pair, when the selected person's block has one.
  const ladder = Story.ladderLink(R.sel, n.who);
  if (ladder) head.append(ladder);
  row.append(head);

  for (const [arrow, e] of [['→', n.out], ['←', n.in]]) {
    const d = document.createElement('div');
    d.className = 'r-dir';
    const a = document.createElement('span'); a.className = 'r-arrow'; a.textContent = arrow;
    const chip = document.createElement('span');
    // An absent direction is a DASH, not a blank: nobody wrote it, which is a state.
    chip.className = 'r-chip ' + (e ? relClass(e.type) : 'r-nochip');
    chip.textContent = e ? e.type : '—';
    const note = document.createElement('span');
    note.className = 'r-note' + (e ? '' : ' none');
    note.textContent = e ? (e.note || '') : 'no record';
    d.append(a, chip, note);
    row.append(d);
  }
  return row;
}
