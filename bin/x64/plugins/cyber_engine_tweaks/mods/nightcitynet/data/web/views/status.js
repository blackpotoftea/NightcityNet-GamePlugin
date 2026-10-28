// status.js — the runtime overview: link lights, the four stat cards, and the event log.
'use strict';

import { $, set, fmtMs } from '../core/dom.js';
import { S, MAX_EVENTS } from '../core/store.js';
import { getJSON, postJSON } from '../core/api.js';
import { attachStored, claimStored, forgetControl, wireForgetRecent } from './feed-forget.js';

export const MARKUP = `
    <div class="cards">
      <div class="card stat-card">
        <div class="k">LLM LINK</div>
        <div class="v accent" id="s-model">—</div>
        <div class="meta"><span>bg <b id="s-bg">—</b></span><span>persona <b id="s-persona">—</b></span></div>
      </div>
      <div class="card stat-card">
        <div class="k">GAME THREAD</div>
        <div class="v" id="s-frames">—</div>
        <div class="meta"><span>last frame <b id="s-since">—</b></span></div>
      </div>
      <div class="card stat-card">
        <div class="k">PEOPLE NEARBY</div>
        <!-- SIBLINGS, not nested: set() writes textContent, and a #s-people-known INSIDE #s-people
             is deleted by the first write to its parent. -->
        <div class="v"><span id="s-people">—</span><span class="unit" id="s-people-known"></span></div>
        <div class="meta"><span>feed <b id="s-feed">idle</b></span></div>
      </div>
      <div class="card stat-card">
        <div class="k">VOICE</div>
        <div class="v" id="s-tts">—</div>
        <div class="meta"><span>keys <b id="s-keys">—</b></span></div>
      </div>
    </div>

    <!-- Who is with V and what their body is running on, one sheet per member. The EVENT STREAM's
         shape (.card + .card-head) because it stacks directly above it. Hidden entirely when nobody
         is following -- an empty card here reads as a fault, and solo is the normal case.
         Read natively on the DLL's tick, refreshed on the SSE notice (app.js). -->
    <div class="card party-strip" id="party-strip" hidden>
      <div class="card-head"><span>PARTY</span><span class="right" id="party-count">0</span></div>
      <div class="party-blocks" id="party-blocks"></div>
    </div>

    <div class="split">
      <div class="card grow">
        <div class="card-head">
          <span>EVENT STREAM</span><span class="pulse"></span>
          <span class="right" id="ev-count">0</span>
          <span class="ev-forget-recent" id="ev-forget-recent"></span>
          <button id="ev-all" type="button">all</button>
          <button id="ev-clear" type="button">clear</button>
        </div>
        <!-- The filter IS the legend: every type that can arrive, its colour, and how many have.
             Built at runtime from EV_TYPES plus anything unlisted that turns up. -->
        <div class="ev-filter" id="ev-filter"></div>
        <ol id="events" class="events"></ol>
        <p class="empty" id="ev-empty">waiting for events…</p>
      </div>

      <div class="card side">
        <div class="card-head"><span>STORES</span></div>
        <dl class="kv">
          <dt>memory</dt>  <dd id="s-memory">—</dd>
          <dt>schema</dt>  <dd id="s-schema">—</dd>
          <dt>audio</dt>   <dd id="s-audio">—</dd>
          <dt>story</dt>   <dd id="s-story">—</dd>
          <dt>trace</dt>   <dd id="s-trace">—</dd>
          <dt>llm key</dt> <dd id="s-llmkey">—</dd>
          <dt>tts key</dt> <dd id="s-iwkey">—</dd>
          <dt>data</dt>    <dd id="s-datadir" class="path">—</dd>
          <dt>serving</dt> <dd id="s-static" class="path">—</dd>
        </dl>
      </div>
    </div>`;

export function wire() {
  $('ev-clear').onclick = () => { S.events = []; renderEvents(); };
  wireForgetRecent($('ev-forget-recent'));
  // "all" while anything is hidden reveals everything; pressing it again puts the authored defaults
  // back, so getting out of a filter you did not mean to set is one click and needs no memory.
  $('ev-all').onclick = () => {
    if (S.evOff.size) S.evOff.clear();
    else for (const [type, d] of Object.entries(EV_TYPES)) if (!d.on) S.evOff.add(type);
    renderEvents();
  };
}

export function renderLights() {
  $('light-server').classList.toggle('on', S.live);
  const g = $('light-game');
  g.classList.toggle('on', S.live && S.ticking);
  // Server up, game frozen: a load screen or a hang, and every value on the page is stale.
  g.classList.toggle('bad', S.live && !S.ticking);

  const b = $('link-badge');
  b.classList.toggle('on', S.live && S.ticking);
  b.classList.toggle('warn', S.live && !S.ticking);
  // Not set(): the badge's own classes are `on`/`warn`, which set() would strip. Guarded by hand --
  // a tick arrives twice a second and this said the same three words every time.
  const label = !S.live ? '● LINK OFFLINE' : (S.ticking ? '● LINK ONLINE' : '● GAME NOT TICKING');
  if (b.textContent !== label) b.textContent = label;
}

export function renderGame() {
  const g = (S.status && S.status.game) || {};
  set('s-frames', g.frames != null ? g.frames.toLocaleString() : '—');
  set('s-since', g.sinceMs == null || g.sinceMs < 0 ? 'never' : fmtMs(g.sinceMs) + ' ago', g.ticking ? 'ok' : 'bad');
}

export function renderStatus() {
  const st = S.status; if (!st) return;
  const h = st.host || {}, sv = st.server || {};

  set('t-uptime', fmtMs(st.uptimeMs));
  // Through set(), not a direct write: these never change, and rewrote themselves every poll.
  set('addr', (sv.bind || '127.0.0.1') + ':' + (sv.port || ''));
  // Which build is answering -- on every tab, so a bug report never has to ask.
  set('brand-sub', st.version ? 'v' + st.version : '');
  renderGame();

  set('s-model', h.llmModel || '—');
  set('s-bg', h.backgroundModel || '—');
  set('s-persona', h.personaModel || '—');
  set('s-tts', h.ttsBackend || 'none');
  // THE SPEAKING SERVICE'S KEY, whichever it is. `ttsKeySet` is absent on an older DLL, and the
  // Inworld-only field is the honest answer there -- that build had no other service.
  const ttsKey = h.ttsKeySet !== undefined ? h.ttsKeySet : h.inworldKeySet;
  set('s-keys', (h.llmKeySet ? 'llm' : '—') + ' / ' + (ttsKey ? 'tts' : '—'));

  const yn = (id, ok, y, n) => set(id, ok ? (y || 'ok') : (n || 'off'), ok ? 'ok' : 'warn');
  yn('s-memory', h.memoryOk); yn('s-audio', h.audioOk);
  yn('s-story', h.storyOk, 'loaded', 'none'); yn('s-trace', h.traceEnabled, 'on', 'off');
  // Whether a key EXISTS, never its value — the DLL does not send it.
  yn('s-llmkey', h.llmKeySet, 'set', 'MISSING'); yn('s-iwkey', ttsKey, 'set', 'MISSING');
  set('s-datadir', h.dataDir || '—');
  set('s-static', (sv.staticDir || '—') + (sv.staticOk ? '' : '  (MISSING)'), sv.staticOk ? null : 'bad');
  const sc = schemaLine(st.memory);
  set('s-schema', sc.text, sc.cls);
}

// The co-save's schema and who wrote the loaded save (save-versioning.md §9). A failed load wins the
// line: the store is reset to current, so the number alone would read healthy.
export function schemaLine(m) {
  if (!m || typeof m !== 'object') return { text: '—', cls: null };
  const mig = m.migration || {};
  if (mig.ok === false) {
    return { text: 'FAILED at ' + (mig.step || '?') + (mig.source ? ' (' + mig.source + ')' : ''), cls: 'bad' };
  }
  if (typeof m.schema !== 'number') return { text: 'unreadable', cls: 'bad' };
  // No stamp and an unreadable stamp are different answers; the second is not "healthy".
  const stampLost = m.writtenByKnown === false;
  const by = m.writtenBy ? ' · by ' + m.writtenBy : (stampLost ? ' · by ?' : '');
  if (mig.newer || m.schema > m.schemaTarget) {
    return { text: m.schema + ' (newer than ' + m.schemaTarget + ')' + by, cls: 'warn' };
  }
  return { text: String(m.schema) + by, cls: stampLost ? 'warn' : 'ok' };
}

// ---------------------------------------------------------------------------
// party blocks — who is with V and what their body is running on
// ---------------------------------------------------------------------------

// The pools worth a meter, in draw order -- four bars is a glance, ten is a table. Everything else
// the DLL sends stays in the /api/vitals payload. `points` = show current/max as well as the pct.
const VITAL_BARS = [
  { key: 'Health',     label: 'hp',     hue: 'hp',     points: true  },
  { key: 'Stamina',    label: 'stam',   hue: 'stam',   points: true  },
  { key: 'Memory',     label: 'ram',    hue: 'ram',    points: false },
  { key: 'Overshield', label: 'shield', hue: 'shield', points: false },
];

// One bar, or nothing. An absent pool draws NO bar rather than an empty one: a civilian has no RAM,
// and an empty meter reads as "out of RAM". Same for a pool with no maximum. npc-vitals.md §4.
function vitalBar(spec, p) {
  if (!p || p.present !== true || typeof p.pct !== 'number') return null;
  const row = document.createElement('div');
  row.className = 'vbar';

  const k = document.createElement('span');
  k.className = 'vbar-k';
  k.textContent = spec.label;

  const track = document.createElement('span');
  track.className = 'vbar-track';
  const fill = document.createElement('i');
  fill.className = 'vbar-fill ' + spec.hue;
  fill.style.width = Math.max(0, Math.min(100, p.pct)) + '%';

  // Inside the bar, not beside it: a number in its own column reads as a separate value. Points on
  // the pools whose size means something -- max health is 60 on a civilian and 1800 on Panam.
  const v = document.createElement('span');
  v.className = 'vbar-v';
  v.textContent = spec.points && typeof p.value === 'number' && p.max > 0
    ? p.pct + '%  ' + Math.round(p.value) + '/' + Math.round(p.max)
    : p.pct + '%';

  track.append(fill, v);
  row.append(k, track);
  return row;
}

// A sheet that could not be read says WHICH silence it is: never read, body gone, or the native half
// not running. Three different fixes, so drawing all three as an empty card would merge them.
// ---------------------------------------------------------------------------
// ROSTER VERBS -- the same five npc/RosterVerbs implements, asked for over /api/action.
//
// THE NAMES COME FROM THE BRIDGE, never from here. Only Lua implements them, so it publishes the
// list at init and this fetches it: a verb added there appears with no JS change, and a typo here
// cannot invent a button that quietly does nothing.
//
// The POST answers QUEUED, never done -- the HTTP thread may not touch the game. The outcome arrives
// later on the SSE feed as an `action` frame quoting the id, which onActionResult renders.
//
// STATE, NOT ELEMENTS. The strip rebuilds wholesale every five seconds and on every vitals notice,
// so holding the pressed BUTTON would mean writing the outcome into a detached node -- invisible,
// while the fresh button looked untouched. Everything here is keyed by npcId and re-read on render.
// ---------------------------------------------------------------------------

let VERBS = [];                 // [] until the fetch lands, and [] is "no buttons", not "none exist"
let inFlight = null;            // { id, npcId, at } -- ONE, because the DLL holds a single slot
const said = new Map();         // npcId -> { text, bad } -- what the last verb answered

// A COMMAND CAN VANISH WITHOUT AN ANSWER, and then nothing would ever re-enable the buttons: the
// session boundary clears the DLL's slot, so a click made just before a fast travel is dropped and
// no `action` frame is ever emitted for it. Rather than wire a second notification for the abandoned
// id, the wait expires -- which also covers a game that closed mid-command.
const WAIT_MS = 10000;

// Checked on every render (the strip redraws at least every 5s), so no timer is needed.
function expireStuck() {
  if (!inFlight || Date.now() - inFlight.at < WAIT_MS) return false;
  said.set(inFlight.npcId, { text: 'no answer from the game — it may have been dropped', bad: true });
  inFlight = null;
  return true;
}

const VERB_LABEL = {
  unfollow: 'Unfollow', unsummon: 'Unsummon', dismiss: 'Dismiss',
  summon: 'Summon', bring: 'Summon to V', gotolookat: 'Go to look-at',
};

export async function loadVerbs() {
  try {
    const r = await getJSON('api/actions');
    VERBS = (r && Array.isArray(r.verbs)) ? r.verbs : [];
  } catch (e) {
    VERBS = [];   // the mod is down; the roster still renders, just without buttons
  }
  renderVitals();
}

function note(npcId, text, bad) {
  said.set(npcId, { text, bad: !!bad });
  renderVitals();               // one render path, so the strip cannot disagree with the state
}

async function fire(verb, vit) {
  if (inFlight) return;         // the slot is taken; the buttons already show it
  const npcId = vit.npcId;
  inFlight = { id: null, npcId, at: Date.now() };
  note(npcId, 'asking…', false);

  // WRAPPED, because postJSON does NOT wrap its own fetch -- a transport failure rejects, and an
  // escape from here would leave inFlight set with no id, disabling every button on every sheet
  // until the page is reloaded. Hazard 10 makes that routine: at six open documents the fetch fails
  // inside the browser and reaches no server at all.
  let r;
  try {
    r = await postJSON('api/action', { verb, npcId, how: vit.how || '' });
  } catch (e) {
    inFlight = null;
    note(npcId, 'the panel could not reach the mod — is the game running?', true);
    return;
  }

  if (r && r.ok && r.id) {
    // QUEUED. Nothing has happened yet, and saying "done" here would be a lie the panel could not
    // take back -- the outcome arrives frames later, over SSE.
    inFlight = { id: r.id, npcId, at: Date.now() };
    note(npcId, 'queued', false);
    return;
  }
  inFlight = null;
  // BUSY IS NOT AN ERROR, it is "one at a time": a single slot on the other side, and the route says
  // so rather than dropping the click.
  note(npcId, r && r.busy ? 'another command is still running — try again'
                          : ((r && r.error) || 'the mod refused that'), true);
}

/** An `action` frame off the SSE feed: the outcome of a click made some frames ago. */
export function onActionResult(ev) {
  // MATCHED BY ID. Another tab's click, or one from before a reload, must not free our buttons.
  if (!ev || !ev.id || !inFlight || inFlight.id !== ev.id) return;
  const npcId = inFlight.npcId;
  inFlight = null;
  note(npcId, ev.said || (ev.ok ? 'done' : 'failed'), !ev.ok);
}

function verbRow(vit) {
  if (!VERBS.length) return null;
  const row = document.createElement('div');
  row.className = 'party-verbs';
  for (const verb of VERBS) {
    const b = document.createElement('button');
    b.className = 'party-verb';
    // The published name is the fallback label, so a verb added in Lua is usable before anyone
    // writes it a nicer word here.
    b.textContent = VERB_LABEL[verb] || verb;
    // EVERY button, on every sheet: the DLL holds ONE slot, so while a command is in flight nothing
    // else can be sent, and a button that still looks pressable is a button that lies.
    b.disabled = inFlight !== null;
    b.onclick = () => fire(verb, vit);
    row.append(b);
  }
  return row;
}

function partyBlock(vit) {
  // A SHEET inside the card, not a card of its own -- the panel is the card (see MARKUP).
  const card = document.createElement('div');
  card.className = 'party-sheet';

  const head = document.createElement('div');
  head.className = 'party-who';
  const who = document.createElement('b');
  // The name the tick stamped from the roster. An npcId is a storage key (`anon_9004891`); the
  // fallback stays only so a row with neither is visible rather than blank.
  who.textContent = vit.name || vit.npcId;
  const how = document.createElement('span');
  how.className = 'party-how';
  // The stance is what they are DOING about V, which is the other half of "party status".
  how.textContent = vit.stance || 'follow';
  head.append(who, how);
  card.append(head);

  // THE OUTCOME LINE IS ALWAYS THERE, empty until a verb answers -- a line that appears and shifts
  // the card is harder to read than one that fills in place. Filled from state, so a re-render
  // mid-command does not lose what the last verb said.
  const line = document.createElement('p');
  line.className = 'party-said';
  const last = said.get(vit.npcId);
  if (last) { line.textContent = last.text; if (last.bad) line.classList.add('bad'); }
  card.append(line);

  if (vit.ok !== true) {
    const p = document.createElement('p');
    p.className = 'party-why';
    p.textContent = vit.why === 'no body' ? 'streamed out — no body to read'
                  : (vit.why || 'unreadable');
    card.append(p);
    // A BODY WE CANNOT READ IS EXACTLY WHEN SUMMON MATTERS -- they streamed out, and bringing them
    // back is the point. So the verbs stay, even here.
    const gone = verbRow(vit);
    if (gone) card.append(gone);
    return card;
  }

  const pools = vit.pools || {};
  let drew = 0;
  for (const spec of VITAL_BARS) {
    const bar = vitalBar(spec, pools[spec.key]);
    if (bar) { card.append(bar); drew++; }
  }
  if (!drew) {
    const p = document.createElement('p');
    p.className = 'party-why';
    p.textContent = 'read, but this body has none of the pools we ask about';
    card.append(p);
  }

  // Age only once it is worth doubting: a four-minute-old reading drawn like a live one is the same
  // digits with the opposite truth value.
  if (typeof vit.ageMs === 'number' && vit.ageMs > 3000) {
    const age = document.createElement('p');
    age.className = 'party-why';
    age.textContent = fmtMs(vit.ageMs) + ' old';
    card.append(age);
  }
  const verbs = verbRow(vit);
  if (verbs) card.append(verbs);
  return card;
}

export function renderVitals() {
  // BEFORE THE ROWS ARE READ, so a wait that has expired is reflected in this same draw rather than
  // the next one. The strip redraws at least every 5s, which is what makes a timer unnecessary.
  expireStuck();
  const strip = $('party-strip'); if (!strip) return;
  const rows = (S.vitals && S.vitals.rows) || [];
  // `inParty` is stamped by the same sweep that took the reading. The tick also reads nearby bodies,
  // and a flag from a second endpoint could disagree with the rows for a poll.
  const party = rows.filter(r => r.inParty === true);

  strip.hidden = party.length === 0;
  set('party-count', String(party.length));
  if (party.length === 0) return;

  const host = $('party-blocks');
  host.replaceChildren();
  for (const r of party) host.append(partyBlock(r));
}

// Types where `to` means an addressee. Not every type: `gm` sends one as payload, defaulting to "V".
const AIMED = new Set(['subtitle', 'addressee', 'done']);

// `addressee` arrives for every tagged sentence and the aim holds for the untagged ones after it.
// Expiry, not just delete-on-done: a cancelled turn emits nothing at all and request ids restart
// each session, so a leftover would aim a stranger.
const aimOf = new Map();          // requestId -> { to, ts }
const AIM_MAX_GAP_MS = 120000;    // measured against the EVENT's clock: the backlog replays old turns
const AIM_MAX_KEPT   = 32;

function aimFor(rq, ts) {
  const hit = aimOf.get(rq);
  if (!hit) return null;
  if (!(ts >= hit.ts && ts - hit.ts <= AIM_MAX_GAP_MS)) { aimOf.delete(rq); return null; }
  return hit.to;
}

export function pushEvent(m) {
  const rq = m.requestId;
  if (rq != null && AIMED.has(m.type)) {
    // Copied, never mutated: app.js still reads the frame it handed us.
    const ts = m.ts || Date.now();
    if (m.type === 'addressee' && m.to) {
      if (aimOf.size >= AIM_MAX_KEPT) aimOf.delete(aimOf.keys().next().value);
      aimOf.set(rq, { to: m.to, ts });
    } else if (m.type === 'subtitle' && !m.to) {
      const to = aimFor(rq, ts);
      if (to) m = { ...m, to };
    } else if (m.type === 'done') {
      if (m.addressee) m = { ...m, to: m.addressee };
      aimOf.delete(rq);
    }
  }
  if (rq != null && m.type === 'error') aimOf.delete(rq);   // ends the turn; carries no addressee
  // THE DLL'S CLOCK, NOT ARRIVAL TIME. Opening the panel replays everything that happened before the
  // page existed (WebServer.cpp, kBacklogEvents), and arrival time would stamp that whole history
  // with the second you pressed F5 — a log where an hour of play happened "just now". `ts` is epoch
  // ms, stamped when the event was broadcast. Falls back for a frame from an older DLL.
  if (m.type === 'stored') {
    const owner = attachStored(m, S.events);
    if (owner) addForget(owner);
  }
  S.events.unshift({ t: m.ts ? new Date(m.ts) : new Date(), m });
  claimStored(S.events[0]);
  if (S.events.length > MAX_EVENTS) S.events.length = MAX_EVENTS;
  // Heartbeats arrive twice a second forever; rebuilding the LIST for one that is filtered out would
  // churn the DOM on a page left open all session. Still stored, so unhiding shows the history, and
  // the chip's count still moves — a hidden type has to keep saying it is happening.
  if (evHidden(m.type)) { renderChips(); return; }
  renderEvents();
}

// One toggle per type: every type EV_TYPES knows about, plus any unlisted one that has actually
// arrived. Unlisted types are only ever added, never assumed — the row is a record of what this
// session has really seen, not a guess at what the DLL might send.
//
// Built once; only the tallies move. A hidden `tick` calls this twice a second forever.
let chipSig = null;                 // which types exist, and which are hidden
const chipTally = new Map();        // type -> the span holding its count

export function renderChips() {
  const counts = new Map();
  for (const e of S.events) {
    const t = e.m.type || '?';
    counts.set(t, (counts.get(t) || 0) + 1);
  }
  const types = [...new Set([...Object.keys(EV_TYPES), ...counts.keys()])];

  const box = $('ev-filter');
  if (!box) return;

  const sig = types.map((t) => t + (evHidden(t) ? '!' : '')).join(',');
  if (sig !== chipSig) {
    chipSig = sig;
    chipTally.clear();
    box.textContent = '';
    for (const type of types) {
      const off = evHidden(type);
      const c = evColor(type);
      const b = document.createElement('button');
      b.type = 'button';
      b.className = off ? 'ev-chip off' : 'ev-chip';
      b.title = type;              // the WIRE name, for anyone matching the panel against a log
      b.style.color = off ? '' : c;
      b.style.borderColor = off ? '' : c + '66';
      b.style.background  = off ? '' : c + '14';

      const name = document.createElement('span');
      name.textContent = evLabel(type);
      // Always present, hidden at zero -- creating it on the first event would rebuild the button.
      const tally = document.createElement('span');
      tally.className = 'n';
      b.append(name, tally);
      chipTally.set(type, tally);

      b.onclick = () => {
        if (off) S.evOff.delete(type); else S.evOff.add(type);
        renderEvents();
      };
      box.append(b);
    }
  }

  for (const type of types) {
    const tally = chipTally.get(type);
    if (!tally) continue;
    const n = counts.get(type) || 0;
    const text = n ? String(n) : '';
    if (tally.textContent !== text) tally.textContent = text;
    if (tally.hidden !== !n) tally.hidden = !n;
  }
}

// HOW EACH WIRE TYPE IS SHOWN. The KEY is the name the DLL emits and Lua dispatches on
// (cet/init.lua:1829) — never edit a key to match its label; renaming one here that later reached
// the wire would unwire the game silently. `label` is this panel's word for it and nothing else's.
//
// The two names that were actively misleading, and why they read the way they do now:
//   subtitle -> "speak"   it carries {text}: the line the NPC actually says
//   speak    -> "audio"   it carries {audio}: a synthesized clip's PATH, not speech
//
// `on: false` is hidden by default — noise on a working turn, and each of them has a louder twin:
// `audio`/`audio end` restate what `speak` already showed, and `tick` is twice a second forever.
//
// Anything unlisted still renders, in the default grey and VISIBLE — a new event type must never be
// invisible just because nobody added it here.
export const EV_TYPES = {
  subtitle:   { label: 'speak',     color: '#5cd8e2', on: true  },
  // WHO A LINE IS FOR. Off not because it is noise but because it is now a DUPLICATE: pushEvent
  // stamps its `to` onto the speak rows of the same turn, which is where "A -> B" is read.
  addressee:  { label: 'speaks to', color: '#4d8a90', on: false },
  transcript: { label: 'heard',     color: '#8ad8a0', on: true  },
  narration:  { label: 'narration', color: '#7fb0d8', on: true  },
  emotion:    { label: 'emotion',   color: '#e2a05c', on: true  },
  action:     { label: 'action',    color: '#e264a8', on: true  },
  memory:     { label: 'memory',    color: '#b18ae8', on: true  },
  error:      { label: 'error',     color: '#e2645c', on: true  },
  thinking:   { label: 'thinking',  color: '#5b6474', on: true  },
  // It closes the TURN, not a sentence, and carries the whole reply as fullText.
  done:       { label: 'turn end',  color: '#5b6474', on: true  },
  // The rows a turn wrote, for the delete on its turn-end row (npc-memory-panel.md §4c).
  stored:     { label: 'stored',    color: '#5b6474', on: false },
  // One row per background LLM call: consolidate, rollup, rank, facts, events, affect, persona.
  // The DLL emits them from the memory store and the persona forge; a session where these never
  // arrive is a session whose NPCs have quietly stopped remembering anything.
  bg:         { label: 'background', color: '#8a94e2', on: true  },
  // A voice being MADE, not used: cloning/cloned/evicted/refused. Rare -- once per character, ever --
  // and `evicted` is the only row in the whole feed where somebody LOSES something, so it is on.
  voice:      { label: 'voice',     color: '#5cd8a0', on: true  },
  gm:         { label: 'gm',        color: '#e2c05c', on: true  },
  resolved:   { label: 'resolve',   color: '#c264e2', on: true  },
  speak:      { label: 'audio',     color: '#4d8a90', on: false },
  audioDone:  { label: 'audio end', color: '#4d8a90', on: false },
  tick:       { label: 'tick',      color: '#5b6474', on: false },
  // Bookkeeping for the PARTY card, not something that happened in the world -- one per changed
  // reading, so a firefight floods the log. Off by default; the chip still counts them.
  vitals:     { label: 'vitals',    color: '#5b6474', on: false },
  // BODY CONTACT, all four off by default: begin/end bracket a pair meeting and parting, and
  // stroke/retreat are the two ends of every single cycle -- ~90 of each in three minutes, which
  // buries every other row on the page. One click brings any of them back, and the chip still shows
  // the running count so a silent detector is told apart from a hidden one.
  'contact.begin':   { label: 'contact',  color: '#e2748a', on: false },
  'contact.end':     { label: 'part',     color: '#a85f6d', on: false },
  'contact.stroke':  { label: 'stroke',   color: '#e2748a', on: false },
  'contact.retreat': { label: 'retreat',  color: '#a85f6d', on: false },
};

const DEFAULT_COLOR = '#8b93a3';

const evLabel = (type) => (EV_TYPES[type] && EV_TYPES[type].label) || type || '?';
const evColor = (type) => (EV_TYPES[type] && EV_TYPES[type].color) || DEFAULT_COLOR;
const evHidden = (type) => S.evOff.has(type || '?');

// Seeded once, at module load, so the defaults above are live before the first frame arrives.
for (const [type, d] of Object.entries(EV_TYPES)) if (!d.on) S.evOff.add(type);

// One row, used by both paths below, so the two cannot render an event differently.
function eventRow(e) {
  const li = document.createElement('li');
  li._ev = e;                       // what this row IS, for the reconcile below
  const t = document.createElement('time');
  t.textContent = e.t.toTimeString().slice(0, 8);
  const ty = document.createElement('span');
  const c = evColor(e.m.type);
  ty.className = 'type'; ty.textContent = evLabel(e.m.type);
  ty.title = e.m.type || '?';   // hover gives you the wire name back
  ty.style.color = c; ty.style.background = c + '1f';
  // WHO, as its own column (like the type pill), so names line up and the eye can follow one
  // NPC down the log. Display name first, durable id as the fallback and on hover.
  const who = document.createElement('span');
  who.className = 'npc';
  who.title = e.m.npcId || '';
  // "A -> B". The speaker is a span too, so both halves render the same way.
  const nm = document.createElement('span');
  nm.textContent = e.m.npc || e.m.npcId || '';
  who.append(nm);
  if (e.m.to && AIMED.has(e.m.type)) {
    const to = document.createElement('span');
    to.className = 'to';
    to.textContent = ' → ' + e.m.to;
    who.append(to);
  }
  const b = document.createElement('span');
  b.className = 'body';
  b.textContent = eventBody(e.m);   // textContent, not innerHTML: untrusted model output
  li.append(t, ty, who, b);
  const f = forgetControl(e);
  if (f) li.append(f);
  return li;
}

// A turn end already drawn when its `stored` arrives gets the delete in place.
function addForget(e) {
  const li = [...$('events').childNodes].find((x) => x._ev === e);
  const f = li && forgetControl(e);
  if (f) li.append(f);
}

// Events only arrive at the top, so new rows are prepended -- rebuilding all 400 to show one
// arrival threw away the reader's selection. Reconciled by identity; a filter change rebuilds.
export function renderEvents() {
  renderChips();
  const list = S.events.filter((e) => !evHidden(e.m.type));
  const n = String(list.length);
  if ($('ev-count').textContent !== n) $('ev-count').textContent = n;
  $('ev-empty').style.display = list.length ? 'none' : '';
  const ol = $('events');

  // How many rows are new above what is drawn. Nothing drawn = all of them, not none.
  const top = ol.firstChild && ol.firstChild._ev;
  const at = !ol.firstChild ? list.length : (top ? list.indexOf(top) : -1);
  if (at < 0 || !keptRowsStillMatch(ol, list, at)) {
    ol.textContent = '';
    for (const e of list) ol.append(eventRow(e));
    return;
  }
  // Oldest first, so each prepend lands under the previous one.
  for (let i = at - 1; i >= 0; --i) ol.prepend(eventRow(list[i]));
  // MAX_EVENTS trims the store's tail; the DOM loses the same rows.
  while (ol.childNodes.length > list.length) ol.lastChild.remove();
}

// Prepending is only enough when nothing moved in the MIDDLE -- revealing a hidden type does, and
// the top row's index alone cannot tell that apart from an arrival. Rows past the end are the trim.
function keptRowsStillMatch(ol, list, at) {
  const rows = ol.childNodes;
  const keep = list.length - at;
  if (keep < 0 || rows.length < keep) return false;
  for (let i = 0; i < keep; ++i) if (rows[i]._ev !== list[at + i]) return false;
  return true;
}

export function eventBody(m) {
  if (m.type === 'tick') return 'frame ' + m.frames + (m.ticking ? '' : '  (game not ticking)');
  // WHO lives in the row's own `npc` column (renderEvents), so it is stripped here along with the
  // plumbing (requestId, index, ts) — a subtitle body is the line itself, not a JSON dump of it.
  // `ts` is the row's TIME column; leaving it in would turn every one-field body into a JSON dump.
  // `to`/`addressee` are the WHO column's other half — but only on AIMED types. On `gm` they are
  // payload, and stripping them there deleted its target from the one place it was labelled.
  const { type, requestId, index, npc, npcId, ts, ...plain } = m;
  const rest = AIMED.has(m.type) ? (({ to, addressee, ...r }) => r)(plain) : plain;
  if (m.type === 'bg') {
    // A background LLM call: task — outcome (round-trip).
    return (rest.task || '?')
         + (rest.note ? ' — ' + rest.note : '')
         + (rest.ms != null ? '  (' + rest.ms + ' ms)' : '');
  }
  if (m.type === 'voice') {
    // Four stages, and the one that matters most is `evicted` — a voice was DELETED to make room, so
    // it names the arriving character too. The generic fallback below would render these as JSON.
    const ms = rest.ms != null ? '  (' + rest.ms + ' ms)' : '';
    if (rest.stage === 'cloning')
      return 'cloning ' + rest.key + ' from ' + (rest.lines || 0) + ' line(s)';
    // Nothing was bought: our clone of this key was already on the account with nothing pointing at it.
    if (rest.stage === 'cloned' && rest.adopted)
      return 'adopted ' + rest.key + ' -> ' + (rest.voiceId || '?') + ' (already on the account)' + ms;
    if (rest.stage === 'cloned')
      return 'cloned ' + rest.key + ' -> ' + (rest.voiceId || '?') + ms
           + (!rest.replaced ? ''
              : rest.replacedDeleted ? ', replacing ' + rest.replaced + ' (deleted)'
                                     : ', replacing ' + rest.replaced + ' (kept: ' + (rest.replacedKept || '?') + ')');
    if (rest.stage === 'evicted')
      return 'EVICTED ' + rest.key + ' (least recently used)'
           + (rest.forKey ? ' to make room for ' + rest.forKey : '');
    if (rest.stage === 'refused')
      return 'no clone for ' + rest.key + ' — ' + (rest.reason || 'unknown') + ms;
    return (rest.stage || '?') + ' ' + (rest.key || '');
  }
  const keys = Object.keys(rest);
  if (!keys.length) return '';
  if (keys.length === 1 && typeof rest[keys[0]] === 'string') return rest[keys[0]];
  return JSON.stringify(rest);
}
