// settings.js — every key in config.defaults.json, two-way bound; the values are the merge with the
// player's config.user.json, and every write lands there (docs/design/config-user-file.md).
//
// The binding rules live here and nowhere else: docs/design/web-debug-menu.md §6.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';
// A secret is not editable in this generic renderer and never will be; the button on those rows
// hands over to the screen that does own them. views/ may import views/ -- only core/ is barred
// from it, and that is what keeps the import graph acyclic.
import { openSetup } from './setup.js';

export const MARKUP = `
    <div class="set-bar">
      <input id="set-filter" type="search" placeholder="filter settings…" autocomplete="off">
      <span class="set-note" id="set-note">every key in config.defaults.json · your values live in config.user.json · edits apply to the running game</span>
      <span class="set-gen" id="set-gen"></span>
    </div>
    <details class="card set-features">
      <summary class="card-head"><span>FEATURES</span><span class="right">on or off · applies in a second or two</span></summary>
      <div class="db-body" id="set-features"></div>
    </details>
    <details class="card set-userfile" id="set-userfile-card" hidden>
      <summary class="card-head"><span id="set-userfile-what">YOUR FILE</span><span class="right" id="set-userfile-path"></span></summary>
      <div class="db-body" id="set-userfile"></div>
    </details>
    <div id="settings" class="settings"></div>`;

// The big features' switches, on top. Their keys are drawn here only, never again in the list below.
export const FEATURES = [
  { id: 'weather.enabled',        label: 'Weather',        text: "Our weather model and the sky it drives. Off: the game's own weather." },
  { id: 'police.enabled',         label: 'Police',         text: "Our police own crimes: reports, calls, the NCPD force. Off: the game's stars." },
  { id: 'gaze.enabled',           label: 'NPC gaze',       text: "Who an NPC's head and eyes turn to. Off: the game's own looks only." },
  { id: 'personal_space.enabled', label: 'Personal space', text: "Cops and gangers warn V for standing close before a fight. Off: the game's escalation." },
  { id: 'holdup.enabled',         label: 'Hold-ups',       text: "V's gun on a civilian holds them up: they hand over cash, run once V is done, and call the police. Off: the game's surrender alone." },
  { id: 'reach_wake.enabled',     label: 'NPCs reach out', text: "People V has a number for text or call now and then when they have not heard from V. Off: only when something happens to them." },
  { id: 'jobs_with_v.enabled',    label: 'Open jobs',      text: "Somebody who gave V a quest knows it is still open and what V's next step is, in person and on the phone. Off: they do not." },
  { id: 'sleep_hours.enabled',    label: 'NPCs sleep',     text: "People sleep at night (or after their shift). A text to somebody asleep waits for their morning and a call rings out; once up, they text or call back. Off: everyone is awake at every hour." },
  { id: 'clothes_as_items.enabled', label: 'Copy clothes as items', text: "EXPERIMENTAL. A copy of ours wears real items: take them off, hand them to V or swap them on the Gear screen, kept across a load. Off: the clothes are drawn on its look. Applies to the next copy spawned." },
  { id: 'target_dot.enabled',     label: 'Target dot',     text: "A small white dot over whoever would answer if V spoke now. Off: no dot." },
  { id: 'news.enabled',           label: 'News',           text: "Police calls, severe weather and the gigs a reporter would cover become N54 stories, read in the anchor's voice on the TVs near V; breaking news cuts in. Off: the game's own news." },
  { id: 'choice_pick.enabled',    label: 'Talk through choices', text: "While the game's own dialogue choices are on screen, say or type what V means and the matching choice is taken. Off: the talk keys say \"Busy\" there, as before." },
  { id: 'performance_capture.enabled', label: 'Performance capture', text: "Every stutter over 50 ms is kept in memory with what ran in it, shown in Debug → Performance Metrics. Nothing goes to disk unless you press Save. Off: only the last 10 s of frame times." },
];
const FEATURE_IDS = new Set(FEATURES.map((f) => f.id));

// One line per section in plain words; the config file's own comment stays behind "details".
export const SECTIONS = {
  content: 'What may appear on screen. Adult content off is stream-safe.',
  personal_space: 'Cops and gangers warn V for standing too close before they start a fight.',
  weather: 'Our weather model and the sky it drives.',
  police: 'Our police: crime reports, calls and the NCPD response.',
  gaze: "Who an NPC's head and eyes turn to.",
  holdup: 'What a civilian does when V points a gun at them.',
  reach_wake: "People who have not heard from V text or call now and then.",
  sleep_hours: 'When people sleep, and what happens to a text or call while they do.',
  clothes_as_items: 'Copies of NPCs wear real items V can take, give or swap. Experimental.',
  news: 'N54 news written from what happens around V, read on nearby TVs.',
  jobs_with_v: 'Quest givers know what V still has open with them and the next step.',
  target_dot: 'The dot over whoever would answer if V spoke now.',
  performance_capture: 'Stutters kept with what ran in them, for the Performance Metrics pane.',
  phone: "How the game's own text messages reach NPC memory.",
  llm: 'The language model: where it runs, which model does which job, timeouts.',
  tts: 'Who speaks NPC lines out loud: which voice service.',
  inworld: 'The Inworld voice account.',
  http: 'A voice server speaking the OpenAI audio API, local or remote.',
  pocket: 'Pocket TTS: voice cloning that runs on this PC, no account.',
  elevenlabs: 'The ElevenLabs voice account.',
  stt: "V's microphone: hold the talk key, speak, release.",
  memory: 'What people remember about V, and for how long.',
  identity: 'Characters with a game record but no profile of ours: whether they keep one identity across meetings.',
  calendar: 'The clock and story date beside the minimap.',
  perception: 'How far NPCs see and hear what is around them.',
  intimacy: 'How intimate scenes build and end.',
  addressee: 'Working out who a line is spoken to.',
  choice_pick: "Which of the game's own dialogue choices V meant, said or typed while they are on screen.",
  gm: 'The game master: whether somebody acts without being spoken to, and who.',
  spacing: 'How close followers stand, by place, movement and combat.',
  stance: 'Where followers stand during a conversation.',
  move_beside: 'Followers at your shoulder while you walk, jog or crouch.',
  down: 'A companion who goes down, and when they get back up.',
  wait: 'How long a companion told to wait keeps waiting.',
  latency: 'How many NPCs can think and speak at the same time, and how long a first reply waits.',
  conversation: 'When a conversation counts as over.',
  ui: 'On-screen boxes, captions, barks and the in-game chat box.',
  log: 'What goes into the log files.',
  trace: 'The per-turn record of what the model saw and said.',
  audio: 'Volume and distance of NPC voices and sound effects.',
  web: "This panel's web server.",
  tutorial: "The setup wizard's saved answers.",
  telemetry: 'Anonymous usage data you choose to share.',
  redfs: "Reading game archives for the debug panel's RedFS tools.",
  voices: 'Cloned voices: the cast, on-demand clones and limits.',
  locator: 'How the mod tracks where people are, and its frame cost.',
};

// The comment is one paragraph; a line per sentence, a leading `key:` / `key =` in bold. A new
// sentence starts with a capital, a backtick or a key -- never after "e.g." / "i.e." / "vs.".
const KEY = String.raw`[a-z][\w.*<>]*(?:\s*\/\s*[\w.*<>]+)*(?:\s+(?:false|true))?`;
const SENTENCE = new RegExp(String.raw`(?<![ (]e\.g\.|[ (]i\.e\.| vs\.)(?<=[.!?])\s+(?=[A-Z\x60]|${KEY}\s*[:=]\s)`);
const LEAD = new RegExp(String.raw`^(${KEY})\s*([:=])\s+`);
export function helpLines(text) {
  return String(text).split(SENTENCE).map((s) => {
    const m = s.match(LEAD);
    return m ? { key: m[1], rest: s.slice(m[0].length) } : { key: '', rest: s };
  });
}

export function wire() {
  $('set-filter').oninput = (e) => { C.filter = e.target.value; renderSettings(); };
}

// paused game looks identical to a broken one. See docs/design/web-debug-menu.md §6.

// settings — every key in config.defaults.json, two-way bound
//
// THE HAZARD IS THE FEEDBACK LOOP, not the rendering. A write goes browser -> file -> generation ->
// game thread -> rebuild, and the poll that refreshes this page runs the whole time. Without the
// rules below, the refresh overwrites what you are typing, a drag fires one write per pixel, and a
// paused game looks identical to a broken one. See docs/design/web-debug-menu.md §6.
// ---------------------------------------------------------------------------

export const C = {
  schema: null,
  // id -> {phase:'clean'|'editing'|'pending'|'applying'|'stale', token, at, gen, error}
  st: {},
  seq: 0,
  filter: '',
  open: new Set(),   // sections the player opened; every render rebuilds them, so the choice lives here
  openHelp: new Set(),   // ...and the sections whose details they opened
  userOpen: false,       // the YOUR FILE card, as the player left it
  userBroken: false,     // whether the file was broken when that card was last drawn
  generation: -1,
  applied: -1,       // how far the GAME has got; -1 until /api/status has been read once
};

const FLUSH_MS = 250;   // rule 3: coalesce per id, latest wins
const ACK_MS   = 2500;  // rule 4: past this the HTTP server is not answering
const APPLY_MS = 10000; // ...and past this the GAME has not picked the edit up (settle + rebuild)

function fieldState(id) { return (C.st[id] ||= { phase: 'clean' }); }

// ---------------------------------------------------------------------------
// WHICH MODEL A BLANK BOX ACTUALLY USES
// ---------------------------------------------------------------------------
// There are eleven model keys and nine of them ship EMPTY, because empty means INHERIT. The generic
// renderer draws that as an empty text box, which is the one thing it cannot say: the box looks
// unset, and unset looks broken. It also hides the question people actually have -- "is summary
// running gemma or not?" -- behind knowing the fallback chain by heart.
//
// The chains are NOT uniform and guessing them wrong is worse than not showing them. Taken from
// Config.h/ModHost::Create, where each one is argued individually:
//   the six background jobs, and gm -> background_model -> model
//   persona and resolver                                -> model   (NOT background: they rank a
//                                                          character, the judgement cheap models
//                                                          were measured failing at)
//   vision                                              -> NOTHING. The one key that never falls
//                                                          back: an image sent to a text-only model
//                                                          is an error, not a worse answer, so
//                                                          empty means the channel is OFF.
const INHERITS = {
  'llm.background_model':  ['llm.model'],
  'llm.summary_model':     ['llm.background_model', 'llm.model'],
  'llm.consolidate_model': ['llm.background_model', 'llm.model'],
  'llm.facts_model':       ['llm.background_model', 'llm.model'],
  'llm.rank_model':        ['llm.background_model', 'llm.model'],
  'llm.events_model':      ['llm.background_model', 'llm.model'],
  'llm.affect_model':      ['llm.background_model', 'llm.model'],
  'llm.gm_model':          ['llm.background_model', 'llm.model'],
  'llm.persona_model':     ['llm.model'],
  'llm.resolver_model':    ['llm.model'],
  'llm.vision_model':      [],           // deliberately empty: no fallback exists
};

function schemaValue(id) {
  if (!C.schema) return undefined;
  for (const sec of C.schema.sections)
    for (const f of sec.fields) if (f.id === id) return f.value;
  return undefined;
}

function cacheSchemaValue(id, v) {
  if (!C.schema) return;
  for (const sec of C.schema.sections)
    for (const f of sec.fields) if (f.id === id) { f.value = v; return; }
}

// EMPTY MEANS EXACTLY WHAT C++ MEANS BY IT, which is `.empty()` -- no trimming, anywhere
// (ModHost::Create tests model.empty(), ConfigApi::SetValue stores the string verbatim, and the
// control is a plain text input). This used to .trim(), so a value of " " -- one stray space left
// behind while clearing a field -- read as "inherits google/gemini-3.5-flash" here while the game
// posted model:" " and every call 400'd off the hot path. The hint is the one place you would look,
// so it must not be the one place that is confidently wrong.
const isSet = (v) => String(v ?? '') !== '';

// {text, off, provisional} for the hint, or null when the field carries its own value.
function inheritHint(id) {
  if (!Object.hasOwn(INHERITS, id)) return null;
  const chain = INHERITS[id];
  if (isSet(schemaValue(id))) return null;          // set explicitly: nothing to explain

  // THE ACK ONLY MEANS THE FILE WAS WRITTEN -- the same warning commitField carries. This hint
  // names a model as though it were the one running, and for an `applies: reload` section that is
  // not true until the game thread has re-read the file. On a load screen it may not for minutes.
  // So a hint whose own field, or whose source, is still in flight says so rather than asserting a
  // model the game is demonstrably not using yet: the edited row would otherwise read
  // "saved -- game not reading it" while the row beside it names the new model as fact.
  const inFlight = [id, ...chain].some((x) => {
    const p = C.st[x]?.phase;
    return p === 'pending' || p === 'applying' || p === 'stale';
  });
  const tag = inFlight ? ' · not applied yet' : '';

  if (!chain.length) return { text: 'empty → this channel is OFF', off: true };
  for (const src of chain) {
    const v = schemaValue(src);
    if (isSet(v)) return { text: `inherits ${v}${tag}`, from: src, provisional: inFlight };
  }
  return { text: 'inherits (nothing set anywhere in the chain)', off: true };
}

// Recompute every hint in place. Called after a render and after any successful write, because a
// change to `background_model` silently moves what SIX other blank fields resolve to -- and a hint
// that goes stale the moment you use it is worse than no hint.
function refreshInherits() {
  for (const el of document.querySelectorAll('[data-inherit]')) {
    const h = inheritHint(el.dataset.inherit);
    el.textContent = h ? h.text : '';
    el.classList.toggle('off', !!(h && h.off));
    el.classList.toggle('provisional', !!(h && h.provisional));
  }
}

async function commitField(id, value) {
  const s = fieldState(id);
  const token = 'c' + (++C.seq);
  // s.gen MUST be cleared. fieldState returns the LIVE object, so a field edited again while an
  // earlier write was still applying would carry the old generation through 'pending' -- and if this
  // POST then times out, the ACK_MS branch marks it stale WITH that stale gen attached, which the
  // rescue in noteConfigState reads as "caught up" and paints applied. The discriminator there is
  // "a stale with no generation was never acknowledged"; this is what keeps that true.
  s.phase = 'pending'; s.token = token; s.at = performance.now(); s.error = null; s.gen = null;
  paintState(id);
  try {
    const r = await fetch('api/set', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id, value, token }),
    });
    const m = await r.json();
    if (C.st[id]?.token !== token) return;            // a newer write already owns this field
    if (m.ok) {
      // Rule 2: the ACK is authoritative. The server may have coerced (2.7 -> 2 for an int field),
      // and showing what you typed instead of what was stored is how a panel starts lying.
      setFieldValue(id, m.value);
      // The cached schema is what the inherit hints read. Without this write-back, clearing
      // summary_model still showed the OLD model as its own value until the next poll, and setting
      // background_model left six sibling hints naming the model it used to be.
      cacheSchemaValue(id, m.value);
      refreshInherits();
      C.generation = m.generation ?? C.generation;
      // THE ACK ONLY MEANS THE FILE WAS WRITTEN. It comes off the HTTP thread the moment the write
      // lands; the game thread has not looked at it yet and, on a load screen, may not for minutes.
      // So the field stays 'applying' until /api/status reports the game has caught up to THIS
      // generation -- except for `restart`, which by definition never will.
      C.st[id] = m.applies === 'restart'
        ? { phase: 'clean', applies: m.applies }
        : { phase: 'applying', applies: m.applies, gen: C.generation, at: performance.now() };
      renderGeneration();
    } else {
      C.st[id] = { phase: 'clean', error: m.error || 'rejected' };
    }
  } catch (e) {
    C.st[id] = { phase: 'clean', error: 'no answer' };
  }
  paintState(id);
}

const flushTimers = {};
function queueCommit(id, value) {
  clearTimeout(flushTimers[id]);
  flushTimers[id] = setTimeout(() => commitField(id, value), FLUSH_MS);
}

function setFieldValue(id, v) {
  const el = document.querySelector(`[data-field="${CSS.escape(id)}"]`);
  if (!el) return;
  if (el.type === 'checkbox') el.checked = !!v;
  else if (el.tagName === 'TEXTAREA') el.value = JSON.stringify(v, null, 1);
  else if (el.tagName === 'SELECT') el.value = JSON.stringify(v);
  else el.value = v;
}

function paintState(id) {
  const host = document.querySelector(`[data-state="${CSS.escape(id)}"]`);
  if (!host) return;
  const s = fieldState(id);
  const txt = s.error ? s.error
            : s.phase === 'pending'  ? '…'
            : s.phase === 'applying' ? 'saved, applying…'
            : s.phase === 'stale'    ? 'saved — game not reading it'
            : s.applies === 'restart' ? 'needs restart'
            : s.applies              ? 'applied'
            : '';
  host.textContent = txt;
  host.className = 'state ' + (s.error ? 'err'
                             : (s.phase === 'pending' || s.phase === 'applying') ? 'pending'
                             : s.phase === 'stale' ? 'stale' : s.applies ? 'ok' : '');
}

function renderGeneration() {
  const el = $('set-gen');
  if (!el) return;
  // Both numbers, always. The gap IS the state -- "generation 7, applied 5" says the game is two
  // edits behind far more precisely than any per-field badge can.
  el.textContent = (C.applied >= 0 && C.applied !== C.generation)
    ? `generation ${C.generation} · applied ${C.applied}`
    : `generation ${C.generation}`;
}

// Called by the /api/status poller (app.js). The game reports how far it has actually got through
// the edits; anything waiting on a generation it has now passed is genuinely live.
export function noteConfigState(cfg) {
  if (!cfg || typeof cfg.applied !== 'number') return;
  C.applied = cfg.applied;
  if (typeof cfg.generation === 'number') C.generation = cfg.generation;
  renderGeneration();
  for (const [id, s] of Object.entries(C.st)) {
    // 'stale' IS RECOVERABLE, and missing that made the timeout permanent. The watchdog flips a
    // field to stale after APPLY_MS, which is the ordinary outcome of editing during a load screen
    // or dragging a slider for ten seconds -- and then the apply lands, and nothing brought it back.
    // The field read "saved — game not reading it" forever, about a setting that was live.
    //
    // `s.gen != null` is the discriminator: the ACK_MS branch also produces 'stale', for a write the
    // SERVER never acknowledged. That one has no generation to catch up to and must stay stale.
    const waiting = s.phase === 'applying' || (s.phase === 'stale' && s.gen != null);
    if (waiting && C.applied >= s.gen) {
      C.st[id] = { phase: 'clean', applies: s.applies };
      paintState(id);
    }
  }
  // ...and the inherit hints, which qualify themselves with "not applied yet" while anything in
  // their chain is in flight. Without this they carry that caveat forever: the phase settles here,
  // and nothing else recomputes them until the next render.
  refreshInherits();
}

// Rule 4: a write with no answer means the game thread is not draining -- a load screen, a pause, a
// hang. Go stale and STOP. Auto-retry would queue a pile of writes that all land at once on resume.
//
// TWO DEADLINES, because there are two waits. ACK_MS is the HTTP round-trip (the DLL is gone or the
// socket hung). APPLY_MS is the longer one: the game settles for a second before it reconfigures,
// then rebuilds the host, so anything under a few seconds would cry wolf on every healthy edit. Past
// it, the file is definitely written and the game definitely has not read it -- which is a real and
// common state (paused on a load screen), and the one this panel used to report as "applied".
setInterval(() => {
  const now = performance.now();
  for (const [id, s] of Object.entries(C.st)) {
    if (s.phase === 'pending'  && now - s.at > ACK_MS)   { s.phase = 'stale'; paintState(id); }
    if (s.phase === 'applying' && now - s.at > APPLY_MS) { s.phase = 'stale'; paintState(id); }
  }
}, 500);

export async function loadSettings() {
  // An empty settings page and a failed fetch must not look identical.
  try {
    C.schema = await getJSON('api/config');
  } catch (e) {
    const host = $('settings');
    if (host) {
      host.textContent = '';
      const t = document.createElement('div');
      t.className = 'txt';
      t.textContent = 'Could not read the config: ' + String((e && e.message) || e);
      host.append(t);
    }
    return;
  }
  C.generation = C.schema.generation ?? 0;
  renderGeneration();   // NOT a direct write: that dropped the `applied` half until the next poll
  renderSettings();
}

export function renderSettings() {
  const host = $('settings');
  if (!C.schema) return;
  host.textContent = '';
  renderFeatures();
  renderUserFile();
  const q = C.filter.trim().toLowerCase();

  for (const sec of C.schema.sections) {
    const fields = sec.fields.filter((f) => !FEATURE_IDS.has(f.id) &&
      (!q || f.id.toLowerCase().includes(q) || f.label.toLowerCase().includes(q)));
    if (!fields.length) continue;

    const d = document.createElement('details');
    d.className = 'sec';
    d.open = !!q || C.open.has(sec.id);
    d.ontoggle = () => { if (!q) { if (d.open) C.open.add(sec.id); else C.open.delete(sec.id); } };

    const sum = document.createElement('summary');
    const nm = document.createElement('span'); nm.textContent = sec.id;
    const ct = document.createElement('span'); ct.className = 'count'; ct.textContent = fields.length;
    const ap = document.createElement('span');
    ap.className = 'applies' + (sec.applies === 'restart' ? ' restart' : '');
    ap.textContent = sec.applies;
    sum.append(nm, ct, ap);
    d.append(sum);

    const brief = SECTIONS[sec.id];
    if (brief) {
      const p = document.createElement('p');
      p.className = 'help';
      p.textContent = brief;
      d.append(p);
    }
    if (sec.help) {
      // The config file's own comment, verbatim, one sentence a line.
      const more = document.createElement('details');
      more.className = 'help-more';
      more.open = C.openHelp.has(sec.id);
      more.ontoggle = () => { if (more.open) C.openHelp.add(sec.id); else C.openHelp.delete(sec.id); };
      const ms = document.createElement('summary');
      ms.textContent = 'details';
      more.append(ms);
      for (const ln of helpLines(sec.help)) {
        const p = document.createElement('p');
        if (ln.key) { const k = document.createElement('b'); k.textContent = ln.key; p.append(k, ' '); }
        p.append(ln.rest);
        more.append(p);
      }
      d.append(more);
    }

    for (const f of fields) d.append(renderField(f));
    host.append(d);
  }

  // REPAINT. Every row above was just rebuilt with an EMPTY state span, while C.st still holds the
  // real phases -- so typing in the filter box, or leaving the tab and coming back (app.js re-runs
  // loadSettings on every setTab), silently wiped "saved, applying…", "saved — game not reading it"
  // and every error string off fields that were still in exactly those states.
  for (const id of Object.keys(C.st)) paintState(id);
  refreshInherits();
}

// A feature whose key the config does not have (an older install) is said, not dropped.
function renderFeatures() {
  const host = $('set-features');
  if (!host) return;
  host.textContent = '';
  const byId = new Map();
  for (const sec of C.schema.sections) for (const f of sec.fields) byId.set(f.id, f);
  for (const ft of FEATURES) {
    const f = byId.get(ft.id);
    const row = document.createElement('div');
    row.className = 'fld';
    const nm = document.createElement('div');
    nm.className = 'nm';
    const b = document.createElement('b'); b.textContent = ft.label;
    nm.append(b, document.createTextNode('  ' + ft.text));
    row.append(nm);
    const ctl = document.createElement('div');
    ctl.className = 'ctl';
    if (f && f.type === 'bool') {
      const el = makeControl(f);
      el.dataset.field = f.id;
      ctl.append(el);
    } else {
      ctl.append(document.createTextNode(`no ${ft.id} in this config`));
    }
    const st = document.createElement('span');
    st.className = 'state';
    st.dataset.state = ft.id;
    ctl.append(st);
    row.append(ctl);
    host.append(row);
  }
}

// The player's config.user.json, only when there is something to say about it: it did not parse (the
// game runs on the defaults until it is fixed), or it holds keys this version does not read -- a
// renamed key nobody wrote a ladder step for, shown with its value rather than silently lost
// (docs/design/config-user-file.md §6). A healthy file with no orphans shows nothing.
function renderUserFile() {
  const card = $('set-userfile-card');
  const host = $('set-userfile');
  if (!card || !host) return;
  const s = C.schema;
  const orphans = Array.isArray(s.orphans) ? s.orphans : [];
  const broken = s.user_file && s.user_file_ok === false;
  card.hidden = !broken && !orphans.length;
  // A broken file is a warning and opens itself once; ignored keys are a note, closed until asked for.
  if (broken !== C.userBroken) { C.userBroken = broken; C.userOpen = !!broken; }
  card.open = C.userOpen;
  card.ontoggle = () => { C.userOpen = card.open; };
  const what = $('set-userfile-what');
  if (what) what.textContent = broken ? 'YOUR FILE · COULD NOT BE READ'
    : `YOUR FILE · ${orphans.length} key${orphans.length === 1 ? '' : 's'} this version ignores`;
  const path = $('set-userfile-path');
  if (path) path.textContent = s.user_file || '';
  host.textContent = '';
  if (broken) {
    const p = document.createElement('p');
    p.className = 'help';
    p.textContent = 'Your file could not be read, so the game is running on the defaults: ' + (s.user_error || 'not JSON') +
      '. Fix it or delete it; a setting saved here recreates it.';
    host.append(p);
  }
  if (orphans.length) {
    const p = document.createElement('p');
    p.className = 'help';
    p.textContent = 'In your file, not read by this version:';
    host.append(p);
    for (const o of orphans) {
      const row = document.createElement('div');
      row.className = 'fld';
      const nm = document.createElement('div');
      nm.className = 'nm';
      const b = document.createElement('b'); b.textContent = o.id;
      nm.append(b);
      const ctl = document.createElement('div');
      ctl.className = 'ctl';
      ctl.textContent = typeof o.value === 'string' ? o.value : JSON.stringify(o.value);
      row.append(nm, ctl);
      host.append(row);
    }
  }
}

function renderField(f) {
  const row = document.createElement('div');
  row.className = 'fld';

  const nm = document.createElement('div');
  nm.className = 'nm';
  const b = document.createElement('b'); b.textContent = f.label;
  nm.append(b, document.createTextNode('  ' + f.key));
  row.append(nm);

  const ctl = document.createElement('div');
  ctl.className = 'ctl';

  if (f.type === 'secret') {
    // NOT EDITABLE HERE: the schema carries no value, so the generic renderer has nothing to put in
    // a box. The keys screen shows and edits it.
    //
    // What DID change is that "edit data/config.json by hand" is no longer the answer. The two keys
    // that decide whether this mod works at all have their own screen, and a row that says
    // "read-only" while a working editor sits one button away is the kind of stale sentence that
    // sends people off to find the file under MO2's VFS. See views/setup.js.
    const s = document.createElement('span');
    s.className = 'secret';
    const strong = document.createElement('b');
    strong.textContent = f.set ? 'set' : 'not set';
    s.append(document.createTextNode('· '), strong, document.createTextNode(' · '));
    const go = document.createElement('button');
    go.type = 'button';
    go.className = 'secret-go';
    go.textContent = 'SETUP';
    go.onclick = () => openSetup();
    s.append(go);
    ctl.append(s);
  } else {
    const el = makeControl(f);
    el.dataset.field = f.id;
    ctl.append(el);
  }

  // The inherit hint, for model keys only. Rendered even when currently empty of text so
  // refreshInherits() has a node to write into when a sibling field changes.
  if (f.id in INHERITS) {
    const hint = document.createElement('span');
    hint.className = 'inherit';
    hint.dataset.inherit = f.id;
    ctl.append(hint);
  }

  const st = document.createElement('span');
  st.className = 'state';
  st.dataset.state = f.id;
  ctl.append(st);

  row.append(ctl);
  return row;
}

function makeControl(f) {
  let el;
  if (Array.isArray(f.options)) {
    // A sibling `_options_<key>` in config.json: the DLL refuses anything off the list anyway.
    el = document.createElement('select');
    for (const o of f.options) {
      const opt = document.createElement('option');
      opt.value = JSON.stringify(o);
      opt.textContent = String(o);
      el.append(opt);
    }
    el.value = JSON.stringify(f.value);
    el.onchange = () => commitField(f.id, JSON.parse(el.value));
  } else if (f.type === 'bool') {
    el = document.createElement('input');
    el.type = 'checkbox';
    el.checked = !!f.value;
    el.onchange = () => commitField(f.id, el.checked);      // discrete: no debounce needed
  } else if (f.type === 'int' || f.type === 'float') {
    el = document.createElement('input');
    el.type = 'number';
    if (f.type === 'float') el.step = 'any';
    el.value = f.value;
    // Rule 3 + rule 5 of the design: commit on change (not per keystroke), coalesced.
    el.oninput  = () => queueCommit(f.id, Number(el.value));
    el.onchange = () => commitField(f.id, Number(el.value));
  } else if (f.type === 'json') {
    el = document.createElement('textarea');
    el.value = JSON.stringify(f.value, null, 1);
    el.onchange = () => {
      let v;
      try { v = JSON.parse(el.value); }
      catch { C.st[f.id] = { phase: 'clean', error: 'not valid JSON' }; paintState(f.id); return; }
      commitField(f.id, v);
    };
  } else {
    el = document.createElement('input');
    el.type = 'text';
    el.value = f.value ?? '';
    el.onchange = () => commitField(f.id, el.value);
  }
  // Rule 1: while a control has focus it OWNS its value. Nothing inbound may overwrite it.
  el.onfocus = () => { fieldState(f.id).phase = 'editing'; };
  el.onblur  = () => { const s = fieldState(f.id); if (s.phase === 'editing') s.phase = 'clean'; };
  return el;
}

// ---------------------------------------------------------------------------
// boot
// ---------------------------------------------------------------------------
