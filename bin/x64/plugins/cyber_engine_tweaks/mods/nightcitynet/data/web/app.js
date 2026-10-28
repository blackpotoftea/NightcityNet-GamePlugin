// app.js — the entry point, and deliberately nothing else.
//
// WHAT LIVES HERE: booting, the tab router, and the pollers that feed the views. Everything a tab
// knows about itself -- its markup, its state, its rendering -- lives in views/<tab>.js.
//
// WHY THE POLLERS ARE HERE AND NOT IN core/api.js: they touch views. Putting them in the transport
// module would make core/ import views/ which imports core/, and the import graph would have a
// cycle in it. core/ stays at the bottom, knowing nothing about anybody.
//
// Native ES modules, no bundler. The DLL serves .js as text/javascript (httplib's own mime table),
// which is what module scripts require.
'use strict';

import { $ } from './core/dom.js';
import { S } from './core/store.js';
import { getJSON, openEvents } from './core/api.js';
import { parseRoute } from './core/route.js';

import * as Status   from './views/status.js';
import * as MapState from './views/map-state.js';
import * as MapView  from './views/map.js';
import * as MapPins  from './views/map-pins.js';
import * as Npcs     from './views/npcs.js';
import * as Situation from './views/situation.js';
// WorldState, not World: `pollWorld` below polls /api/world for the MAP tab, and one file holding
// two things called "world" that mean different endpoints is a trap for the next reader.
import * as WorldState from './views/world.js';
import * as Ai       from './views/ai.js';
import * as Voices   from './views/voices.js';
import * as Debug    from './views/debug.js';
import * as Vision   from './views/vision.js';
import * as Prompts  from './views/prompts.js';
import * as Settings from './views/settings.js';
import * as Setup    from './views/setup.js';
import * as Tutorial from './views/tutorial.js';
import { startTour } from './tutorial/tour.js';
import { pollTelemetry } from './views/telemetry-notice.js';
import { paintVoPermission } from './views/vo-permission.js';

// ---------------------------------------------------------------------------
// tabs
// ---------------------------------------------------------------------------

// One row per tab: its title bar text and the module that owns it. The router below is generic over
// this table -- adding a tab is a row here, a file in views/, AND TWO LINES IN index.html: the
// <button class="tab"> and the <section id="view-KEY">. The section is not optional. setTab walks
// EVERY key in this table to hide the others, so one missing section throws on every tab switch,
// including the one at boot -- the whole panel goes blank, not just the new tab.
// test_view_hosts.mjs is the gate; it exists because that shipped once.
const VIEWS = {
  status:   { title: 'Status',   sub: 'runtime overview',             mod: Status },
  map:      { title: 'Map',      sub: 'night city · live positions',  mod: MapView },
  npcs:     { title: 'NPCs',     sub: 'everybody · profiles · memories', mod: Npcs },
  // The roster is LISTED on the NPCs tab too -- it is the list of everybody, and a promoted crowd
  // body with no row in it was unreachable. This tab is where their SITUATION is edited, which is
  // the one thing the merged list does not do.
  situation:{ title: 'Promoted NPCs', sub: 'class · home · work', mod: Situation },
  // A GROUP, not a tab: Quest is its first pane and the others land beside it (views/world.js).
  // The rail entry names the SUBJECT -- what is true in the game right now -- and the strip inside
  // picks the question.
  world:    { title: 'World State', sub: 'quests · the baked catalog against the live journal', mod: WorldState },
  // A GROUP, like World State: Actions is its first pane and the rest of what the model is told
  // lands beside it (views/ai.js). The rail entry names the SUBJECT, the strip picks the question.
  ai:       { title: 'AI',       sub: 'actions · what the model may ask for', mod: Ai },
  voices:   { title: 'Voices',   sub: 'samples · clones · the shared account', mod: Voices },
  debug:    { title: 'Debug',    sub: 'data stores · where the frame went', mod: Debug },
  vision:   { title: 'Vision',   sub: 'the frame a model is given',    mod: Vision },
  prompts:  { title: 'Prompts',  sub: 'data/templates · parsed on save', mod: Prompts },
  settings: { title: 'Settings', sub: 'llm · tts · behaviour',        mod: Settings },
};

// A view's markup is injected the first time you open it, not at load. Mounting everything up front
// would mean a $('id') typo in a tab nobody opened stays silent until the day somebody opens it.
const mounted = new Set();

function mount(tab) {
  if (mounted.has(tab)) return;
  const v = VIEWS[tab];
  const host = $('view-' + tab);
  if (!host) return;
  if (v.stub) {
    const wrap = document.createElement('div');
    const dot = document.createElement('span'); dot.className = 'diamond dim';
    const b = document.createElement('b'); b.textContent = v.title;
    const p = document.createElement('p'); p.textContent = v.stub;
    wrap.append(dot, b, p);
    host.append(wrap);
  } else {
    host.innerHTML = v.mod.MARKUP;   // our own static markup, authored in the module
    if (v.mod.wire) v.mod.wire();
  }
  mounted.add(tab);
}

export function setTab(tab) {
  if (!VIEWS[tab]) tab = 'status';
  // LEAVING A TAB HAS TO STOP ITS POLL, and only the NPCs tab currently has one that costs the mod
  // anything. /api/outfit is not a read-only status call: it drives an archive read, and that read
  // is a SINGLE process-wide slot shared with the in-game Probes tab. A forgotten browser tab left on
  // EQUIPMENT would keep asking for it every two seconds for the life of the page.
  if (S.tab === 'npcs' && tab !== 'npcs') { Npcs.stopEquipPoll(); Npcs.stopProgressPoll(); }
  // SAME RULE, second case. Polling /api/quests IS the subscription -- the game thread walks 378
  // journal entries only while somebody is asking -- so a browser tab left on World State and
  // forgotten would keep paying for it every second for the life of the page.
  if (S.tab === 'world' && tab !== 'world') WorldState.stopPoll();
  if (S.tab === 'debug' && tab !== 'debug') Debug.stopPerfPoll();
  if (S.tab === 'ai' && tab !== 'ai') Ai.stopPoll();
  if (S.tab === 'vision' && tab !== 'vision') Vision.stopPoll();
  S.tab = tab;
  mount(tab);
  for (const b of document.querySelectorAll('.tab')) b.classList.toggle('active', b.dataset.tab === tab);
  for (const k of Object.keys(VIEWS)) $('view-' + k).hidden = (k !== tab);
  $('view-title').textContent = VIEWS[tab].title;
  $('view-sub').textContent   = VIEWS[tab].sub;
  // `#voices/<key>` stays as it is: the key is what the tab was opened on, and a reload keeps it.
  if (parseRoute(location.hash).tab !== tab) location.hash = tab;

  if (tab === 'map')      { MapView.ensureBasemap(); pollWorld(); }
  if (tab === 'status')   pollVitals();   // do not wait a whole interval to fill the card
  if (tab === 'settings') Settings.loadSettings();
  if (tab === 'npcs')     Npcs.loadNpcs();
  if (tab === 'situation') Situation.loadSituations();
  // Polled, not loaded once: the journal moves under us as V plays, and the poll is also what keeps
  // the DLL's sweep alive. stopPoll above is the other half.
  if (tab === 'world')     WorldState.startPoll();
  // Fetched on open, never polled: the verb table is COMPILED into the DLL and the sheet lint is a
  // directory scan. Neither can change while the game runs, so a poller would ask 1800 times an hour
  // for an answer that cannot move.
  // The Promises pane is the exception, polled while it is the pane shown; stopPoll above is its other half.
  if (tab === 'ai')        { Ai.load(); Ai.resumePoll(); }
  // Loaded on open, not polled: the list is a directory scan plus two small files, and nothing about
  // it changes unless this tab changed it.
  if (tab === 'voices')   Voices.loadVoices();
  if (tab === 'debug')    { Debug.loadStores(); Debug.resumePerfPoll(); }
  if (tab === 'vision')   Vision.loadVision();   // and polled while open; stopPoll above is its other half
  // Re-listed on every open, not polled: the templates hot-reload under us (a turn re-stats them),
  // so what is on screen can be stale, and a 38-entry directory scan is not worth a poller.
  if (tab === 'prompts')  Prompts.loadPrompts();
}

// THE ADDRESS IS A WAY IN, not only a record: `#voices/<key>` opens the Voices tab on that key, which
// is what the NPC page's "edit" links to. At boot as well, so the link survives a reload.
function route(boot) {
  const { tab, key } = parseRoute(location.hash);
  // SELECTED FIRST: arriving on the tab, loadVoices opens the selected key itself once the list is
  // in -- opening it here too fetched it twice and painted it once without the list.
  if (tab === 'voices' && key) Voices.select(key);
  if (boot || tab !== S.tab) setTab(tab || 'status');
  else if (S.tab === 'voices' && key) Voices.openVoice(key);
  // `#map/<key>` opens the Map on one POI -- the Location pane's "show on map", and a pasted link.
  // AFTER setTab, not instead of it: showPoi awaits the basemap, and on a cold open the tab has to
  // exist and be visible first or the SVG measures zero and the camera lands nowhere.
  if (tab === 'map' && key) MapView.showPoi(key);
}
addEventListener('hashchange', () => route(false));

// ---------------------------------------------------------------------------
// pollers
// ---------------------------------------------------------------------------

async function pollStatus() {
  try {
    S.status = await getJSON('api/status');
    Status.renderStatus();
    // The status poll is also how the Settings tab learns the game caught up with its writes: the
    // DLL reports the config generation it has actually applied. Cheap, and it means no second
    // poller exists purely to answer "is my edit live yet".
    Settings.noteConfigState(S.status.config);
    // WHO SPEAKS can change with the Voices tab already open -- the setup screen is a modal over it.
    // The tab owns the decision (and its test); this only hands it the reading. NOT gated on the
    // current tab: the reload is one request and the tab may be behind the modal either way.
    Voices.noteStatus(S.status);
    paintVoPermission();
  } catch (e) { /* the SSE light owns "is it up" */ }
}

// POLLING THIS ENDPOINT *IS* THE SUBSCRIPTION. The DLL notes each request and the game thread only
// runs its proximity scan while somebody is asking, so leaving the panel on another tab costs the
// game nothing. Which also means: only poll while the Map tab is actually open.
// TOLD, NOT POLLED FOR — the World State tab's arrangement. Most re-reads are identical to the last
// (a companion standing still), so the store bumps a revision only on a real change and emits
// `vitals` down the SSE stream the panel already holds.
//
// The timer that remains is a KEEP-ALIVE: asking is still the subscription, so something has to hold
// the demand window open. It sends `since`, so an unchanged store answers in a few bytes.
let vitalsRev = 0;

async function pollVitals() {
  if (S.tab !== 'status') return;
  try {
    const v = await getJSON('api/vitals?since=' + vitalsRev);
    if (typeof v.revision === 'number') vitalsRev = v.revision;
    // `unchanged` carries no rows -- overwriting S.vitals with it would blank the card.
    if (v.unchanged === true) return;
    S.vitals = v;
    Status.renderVitals();
  } catch (e) { /* the SSE light owns "is it up" */ }
}

// A reading moved: refetch now rather than lagging the fight by up to five seconds.
function onVitalsChange(rev) {
  if (typeof rev === 'number' && rev === vitalsRev) return;   // already have it
  pollVitals();
}

async function pollWorld() {
  if (S.tab !== 'map') return;
  try { S.world = await getJSON('api/world'); MapPins.renderWorld(); }
  catch (e) { /* the light owns it */ }
}

// The police force for the map (views/map-police.js): its own read, once a second, Map tab only.
let policeBusy = false, policeFails = 0;   // one read in flight: a slow server must not stack them (hazard: six connections)
async function pollPoliceForce() {
  if (S.tab !== 'map' || policeBusy || document.hidden) return;   // nobody looking: no read, no redraw
  policeBusy = true;
  try { S.police = await getJSON('api/police/force', { timeoutMs: 3000 }); policeFails = 0; }
  catch (e) { if (++policeFails >= 3) S.police = null; }   // one slow read keeps the layer; three clear it
  finally { policeBusy = false; }
  MapPins.renderPolice();
}
setInterval(pollPoliceForce, 1000);

// The last Drive To's plan for the map (views/map-drive.js): same rules as the force's read, every 2 s.
let driveBusy = false, driveFails = 0;
async function pollDrivePlan() {
  if (S.tab !== 'map' || driveBusy || document.hidden) return;
  driveBusy = true;
  try { S.drive = await getJSON('api/drive/plan', { timeoutMs: 3000 }); driveFails = 0; }
  catch (e) { if (++driveFails >= 3) S.drive = null; }
  finally { driveBusy = false; }
  MapPins.renderDrive();
}
setInterval(pollDrivePlan, 2000);

// THE STREAM MUST DIE WITH THE PAGE, and nothing was making it. An EventSource never completes, so
// it holds one of the browser's SIX connections per host for as long as its document lives -- and a
// document navigated away from is kept ALIVE in the back/forward cache, connection and all.
//
// MEASURED 2026-08-22: six reloads of the panel left six streams open server-side, none closed, and
// every subsequent request failed with "Failed to fetch" BEFORE reaching the server -- so nothing
// appeared in any log and the panel looked like it simply would not load. The first load always
// worked, which is what made it look intermittent.
//
// pagehide fires for bfcache too, where unload does not; pageshow.persisted is the restore.
let es = null;

function connect() {
  if (es) { es.close(); es = null; }
  es = openEvents('api/events', {
    onOpen:  () => { S.live = true;  Status.renderLights(); },
    onError: () => { S.live = false; S.ticking = false; Status.renderLights(); },
    onMessage: (m) => {
      if (m.type === 'tick') {
        S.ticking = !!m.ticking;
        Status.renderLights();
        if (S.status) {
          S.status.game = { frames: m.frames, sinceMs: m.sinceMs, ticking: m.ticking };
          Status.renderGame();
        }
      }
      // TOLD, NOT POLLED FOR. The quest sweep emits this the moment it sees a state move, so the
      // World State tab refreshes on the change rather than on a timer -- its own poll drops to a
      // keep-alive whose only job is holding the game thread's demand window open.
      if (m.type === 'quests') WorldState.onServerChange(m.revision);
      // Only sent when a reading actually differed, so a quiet street costs nothing.
      if (m.type === 'vitals') onVitalsChange(m.revision);
      // THE OTHER HALF OF A BUTTON PRESS. The POST could only answer `queued`; this is the game
      // thread saying what the verb actually did, quoting the id the POST handed back.
      if (m.type === 'action') { Status.onActionResult(m); Npcs.onActionResult(m); }
      // The typed decision that ran BESIDE this turn, told rather than polled: it is only worth
      // reading while the turn is happening, and the pane may not even be open.
      if (m.type === 'decision') Ai.onDecision(m);
      Status.pushEvent(m);
    },
  });
}

// Release the connection the moment this document stops being the visible one, and take it back if
// the browser restores it from the cache.
addEventListener('pagehide', () => { if (es) { es.close(); es = null; } });
addEventListener('pageshow', (e) => { if (e.persisted && !es) connect(); });

// ---------------------------------------------------------------------------
// boot
// ---------------------------------------------------------------------------

// The camera half calls M.redraw() after it moves; this is where the pins half gets
// attached to it, so neither module has to import the other. See map-state.js.
MapState.M.redraw = MapPins.renderWorld;

for (const b of document.querySelectorAll('.tab')) b.onclick = () => setTab(b.dataset.tab);

// THE KEY GATE RUNS BEFORE ANYTHING ELSE IS WORTH LOOKING AT, and it is deliberately NOT awaited:
// the pollers and the SSE stream below are how you find out the DLL is alive at all, and a fresh
// install staring at a modal still wants the `server` light to be honest. The gate hides the tabs
// itself (body.gated) rather than the boot order deciding it -- see views/setup.js.
// THE GATE IS THE SETUP WIZARD (views/tutorial.js, one page at a time). An install that never finished
// it gets it whatever the keys say; after that, only while a needed key is missing.
Tutorial.install().then((first) => Setup.boot(first));
$('open-keys').onclick = () => { Tutorial.opened(); Setup.openSetup(); };
$('open-tour').onclick = () => startTour();
// A key saved in the gate changes a row the Settings tab has already drawn from its own cached
// schema. Only re-read it when that tab is the one on screen; otherwise setTab does it on the way in.
Setup.K.onClosed = () => {
  Tutorial.closed();
  if (S.tab === 'settings') Settings.loadSettings();
};

route(true);
Status.renderLights();
pollStatus();
// Once, not on a timer: the bridge publishes its verb list at init and it does not change while the
// game runs. No buttons until it lands, which is the honest state -- not a guessed five.
Status.loadVerbs();
connect();
setInterval(pollStatus, 2000);
setInterval(pollWorld, 500);   // no-op unless the Map tab is open; see pollWorld
// 5s, and a KEEP-ALIVE not a refresh: the SSE notice updates the card. This holds the demand window
// open and recovers a missed notice. Coupled to kDemandWindowMs in combat/Vitals.cpp.
setInterval(pollVitals, 5000);
// The engine's question and update notice: rare, and a minute late costs nothing.
pollTelemetry();
setInterval(pollTelemetry, 60000);

// Exposed for the browser harnesses (map_sim, test_npc_api --serve) and the headless DOM checks.
window.__ncn = { S, M: MapState.M, setTab, renderWorld: MapPins.renderWorld };
