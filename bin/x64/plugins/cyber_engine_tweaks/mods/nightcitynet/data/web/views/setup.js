// setup.js - the API-key gate. The first screen a fresh install sees, and the only one it can see
// until the keys the running configuration actually needs are set.
//
// WHY IT BLOCKS. Without an api_key this mod is silently inert: the game loads, the panel is green,
// /api/status says ok, and every LLM call dies off the hot path in a log nobody has open. There was
// no surface anywhere that said "the thing you are missing is a credential" -- the Settings tab
// showed `api_key · not set` as one row among seventy, sorted between `affect_model` and
// `background_model`, which is the same as not saying it. So this goes in FRONT of the panel and
// stays there.
//
// WHAT IT WILL NOT DO IS LIE ABOUT WHAT IS NEEDED. Neither key is unconditionally required -- a
// local Ollama takes none, and tts.backend "none" is a supported text-only install, not a broken
// one. The server decides (native/src/web/KeysApi.h) and sends the REASON with each requirement,
// which is what this screen prints. A gate that will not say why it is blocking is a gate people go
// and delete.
//
// A SAVED KEY STAYS IN ITS BOX, masked until SHOW, so the player can see what they entered. /api/keys
// still carries only `set` and `chars`; the values come from the guarded POST /api/keys/reveal
// (native/src/web/KeysReveal.h), because a GET is readable by a DNS-rebound page.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';
import { installNeedsCard, installSection } from './setup-install.js';

// The step strip, the right-hand media and the BACK/NEXT row are the wizard's (views/tutorial.js,
// through K.page); without it they stay hidden and the three cards share #setup-rows.
export const MARKUP = `
  <div class="setup-card" id="setup-card" role="dialog" aria-modal="true" aria-labelledby="setup-title">
    <div class="setup-head">
      <span class="diamond"></span>
      <h1 id="setup-title">Welcome to Night City</h1>
      <p class="setup-lede" id="setup-lede">checking what this install needs…</p>
      <ol class="tut-steps" id="tut-steps" hidden></ol>
    </div>
    <div class="setup-body">
      <div class="setup-rows" id="setup-rows"></div>
      <aside class="tut-right" id="tut-right" hidden></aside>
    </div>
    <div class="tut-foot" id="tut-foot" hidden>
      <button class="tut-btn" id="tut-back" type="button">BACK</button>
      <span class="tut-hint" id="tut-hint"></span>
      <button class="tut-btn ghost" id="tut-skip" type="button">SKIP THIS STEP</button>
      <button class="tut-btn primary" id="tut-next" type="button">NEXT</button>
    </div>
    <div class="setup-foot">
      <span class="setup-verdict" id="setup-verdict"></span>
      <a class="setup-wiki" href="wiki/" target="_blank" rel="noopener">How to use the mod — wiki ↗</a>
      <button class="setup-close" id="setup-close" type="button">CLOSE</button>
    </div>
  </div>`;

// The last /api/keys answer. Exported for the harness; nothing else reads it from outside.
export const K = {
  status: null,
  install: null,   // the last /api/install answer: did the release zip land whole (setup-install.js)
  installWhy: '',  // why it could not be read, when it could not
  mounted: false,
  open: false,
  gated: true,   // is a REQUIRED key still missing; decides click-to-close vs hold-to-skip
  // EVERYTHING PER-KEY THAT OUTLIVES A RENDER lives here, keyed by key id, and NOT in the row.
  //
  // A save or a test ends by refreshing the status, and the refresh REBUILDS EVERY ROW. Anything
  // held in the row is destroyed about 20 ms after it arrives. Same rule as the settings tab's
  // repaint (web-debug-menu.md §6): state that outlives a render must not be stored in the DOM that
  // render throws away. Three separate things learned that the hard way:
  //
  //   results  the last test answer. Was flashed and erased; the button looked like it did nothing.
  //   notes    the transient line ("saved", "calling the model…"). Same erasure, still live after
  //            `results` was fixed, so a successful SAVE showed its confirmation for one frame.
  //   busy     the in-flight lock. This one is not cosmetic: with the lock on the buttons, ANY
  //            other row finishing its own call re-enabled an in-flight row, and a second click is
  //            a second real billed provider call.
  results: {},
  notes:   {},
  busy:    {},
  stored:  {},   // id -> the saved key, from api/keys/reveal; refilled on every status read
  shown:   {},   // id -> true while SHOW is on, so a rebuild does not re-mask the box
  // WHAT THE SERVICE SWITCH SAID, kept out of the DOM for the same reason every other note is: the
  // switch ends by reloading the status, and the reload rebuilds the row the message was sitting in.
  voiceNote: null,   // { text, cls } | null
  sttNote:   null,   // the same, for the microphone picker
  devices:   null,   // /api/stt/devices: what the game can record from
  micCheck:  null,   // the START/STOP check: { recording, device, note, error, result }
  pollTimer: 0,      // re-reads the status while a model downloads
  painted: '',       // the answer last drawn, so a poll that changed nothing does not rebuild the inputs
  // Set once the user has left the gate under their own steam. boot()'s status fetch is not
  // awaited, so without this a slow answer arriving after a skip re-opened the modal underneath them.
  dismissed: false,
  // Called after the gate closes, so the Settings tab can re-read a secret row this screen changed.
  // A hook rather than an import: settings.js already imports THIS module, and the reverse edge
  // would make the graph cyclic.
  onClosed: null,
  // The wizard (views/tutorial.js): paints the current page into #setup-rows on every repaint, in
  // place of all three cards. A hook for the same reason as onClosed: tutorial.js imports this module.
  page: null,
};

// ---------------------------------------------------------------------------
// the two decisions, kept pure so a test can pin them without a DOM
// ---------------------------------------------------------------------------

// GATED IS NOT THE SAME AS "A KEY IS MISSING". An optional key that is unset is a perfectly healthy
// install and must not hold the panel shut; only a REQUIRED one does. `ready` is the server's own
// word for that (KeysApi::KeysStatus) -- recomputing it here would be a second opinion that can
// disagree with the one the mod actually runs on.
export function verdictFor(status) {
  if (!status) return { gated: true, text: 'could not read the key status' };
  if (status.ready) return { gated: false, text: 'everything this install needs is set' };
  const missing = status.missing || [];
  const what = missing.length === 1 ? missing[0] : missing.join(' and ');
  return { gated: true, text: 'still needed: ' + (what || 'a key') };
}

// The pill on one row. Four states, and two of them are the ones that matter:
//
//   VERIFIED vs SET is a real distinction and worth the extra state. "Set" means a string is on
//   disk, which is also true of a typo. Only a test that came back proves the credential works, and
//   that is the whole reason the buttons exist -- so the pill says which one you have.
//   NOT NEEDED vs NOT SET keeps a text-only or local-model install from being told it is broken.
export function rowState(key, result) {
  if (result && result.ok) return { text: 'verified', cls: 'good' };
  if (key.set) return { text: 'set · ' + key.chars + ' chars', cls: 'ok' };
  if (key.required) return { text: 'not set', cls: 'bad' };
  return { text: 'not needed here', cls: 'dim' };
}

// HOW LONG THE SKIP TAKES. Long enough that it cannot be hit by the reflex that closes a dialog,
// short enough not to feel broken. The gate is escapable on purpose -- somebody who knows their
// install is fine, or who wants to look at the panel before setting anything up, must not be held
// hostage by it -- but leaving with keys missing is a decision, so it takes a deliberate act.
export const HOLD_MS = 1200;

// ---------------------------------------------------------------------------
// rendering
// ---------------------------------------------------------------------------

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
}

// Where to sign up for a key, as a link that opens beside the panel. A local address is not a sign-up page.
function whereLink(url) {
  const local = /^https?:\/\/(127\.|localhost)/i.test(url);
  const a = el('a', 'setup-where', local ? url : 'No key yet? Create one here: ' + url);
  a.href = url;
  a.target = '_blank';
  a.rel = 'noopener noreferrer';
  return a;
}

// A key box: masked unless K.shown says otherwise, and the saved key selected on focus so a paste
// replaces it rather than landing on its end. Returns the SHOW/HIDE button.
function secretBox(input, id, stored) {
  input.type = K.shown[id] ? 'text' : 'password';
  // 'new-password', NOT 'off': Chrome and Edge largely ignore `off` on a password field, and what
  // they would otherwise offer to do is file the user's API key into their password manager.
  input.autocomplete = 'new-password';
  input.onfocus = () => { if (stored && input.value === stored && input.select) input.select(); };
  const reveal = el('button', 'ghost', K.shown[id] ? 'HIDE' : 'SHOW');
  reveal.type = 'button';
  reveal.onclick = () => {
    input.type = input.type === 'password' ? 'text' : 'password';
    if (input.type === 'text') K.shown[id] = true; else delete K.shown[id];
    reveal.textContent = input.type === 'password' ? 'SHOW' : 'HIDE';
  };
  return reveal;
}

// postJSON turns a non-2xx into a body, but it does NOT catch a fetch REJECTION -- no connection,
// offline, or the browser out of its six per host. Every caller here needs a value rather than an
// exception, so the rejection becomes an ordinary {ok:false} exactly like a refusal does.
async function post(path, body) {
  try {
    return await postJSON(path, body);
  } catch (e) {
    return { ok: false, error: 'could not reach the mod: ' + String((e && e.message) || e) };
  }
}

// The transient line under a row ("saved", "calling the model…"), repainted after a rebuild. It sits
// in its own node so the test RESULT above it is not disturbed, and so a note left over from a
// previous action does not have to be reasoned about twice.
function paintNote(out, key) {
  let host = out.querySelector('.setup-note');
  const note = K.notes[key.id];
  if (!note) { if (host) host.remove(); return; }
  if (!host) { host = el('div', 'setup-note'); out.append(host); }
  host.textContent = '';
  host.append(el('div', 'msg ' + note.cls, note.text));
}

// WHICH VOICE SERVICE SPEAKS. On this screen and not in the settings tab because it decides which
// key below is required. Each service keeps its own key row, so switching never overwrites a
// credential — and the button says it takes a restart, which is when the host picks its backend.
function renderVoicePicker(tts) {
  const list = Array.isArray(tts && tts.providers) ? tts.providers : [];
  if (!list.length) {
    // An older DLL sends no list. Say what is missing rather than drawing an empty picker.
    const row = el('div', 'setup-row setup-providers');
    const head = el('div', 'setup-row-head');
    head.append(el('b', null, 'Voice service'), el('code', null, 'tts.backend'));
    row.append(head, el('p', 'setup-why', 'This build does not report its voice services, so the '
                                        + 'choice lives in r6\\config\\nightcitynet\\config.user.json under tts.backend.'));
    return row;
  }
  // A BACKEND NOBODY IMPLEMENTS is the one case where nothing is lit, and the server says so in the
  // setting's own words rather than leaving a picker with no highlight to explain itself.
  return renderPicker({
    title: 'Voice service', setting: 'tts.backend', route: 'api/keys/backend', note: 'voiceNote', list,
    why: tts.unknown || 'Who says the lines. Each service has its own key below; the one selected '
                      + 'here is the only one that has to be set.',
  });
}

// WHO LISTENS. The same picker as the voice one, writing stt.backend. Absent on a DLL from before
// the mic, and then nothing is drawn -- that build has no microphone to set up.
function renderSttPicker(stt) {
  return renderPicker({
    title: 'Microphone (speech-to-text)', setting: 'stt.backend', route: 'api/keys/stt',
    note: 'sttNote', list: Array.isArray(stt.providers) ? stt.providers : [], why: stt.why || '',
  });
}

// ONE CHOICE OUT OF A CLOSED SET, posted to `route`. `note` names the K slot its result line lives in.
function renderPicker({ title, setting, route, note, list, why }) {
  const row = el('div', 'setup-row setup-providers');
  const head = el('div', 'setup-row-head');
  head.append(el('b', null, title), el('code', null, setting));
  row.append(head);
  row.append(el('p', 'setup-why', why));

  // Its own result line, like every key row: a shared one overwrites what the reader is looking at.
  // Repainted from K each render, because the switch reloads the status and that rebuilds this row.
  const out = el('div', 'setup-result');
  const paint = () => {
    out.textContent = '';
    if (!K[note]) return;
    out.append(el('div', 'msg ' + (K[note].cls === 'ok' ? 'ok' : 'bad'), K[note].text));
  };
  const say = (text, cls) => { K[note] = { text, cls }; paint(); };
  paint();

  // THE LOCK LIVES IN K, NOT ON THE BUTTON: any row finishing its own call reloads the status, and
  // a DOM-held lock comes back enabled under a call still in flight.
  const BUSY = setting;
  // A LIST, so every service is visible at once and the choice reads as one setting rather than a
  // row of buttons that each look like an action.
  const line = el('div', 'setup-line');
  const pick = el('select');
  pick.className = 'setup-pick';
  // NOTHING SELECTED IS ITS OWN STATE. A browser selects the FIRST option of a select with none
  // marked, so an unimplemented tts.backend would read "Inworld" while the config says otherwise --
  // and picking Inworld to fix it fires no `change`, so nothing would be written. A placeholder
  // holds that slot, and every real choice is then a change.
  if (!list.some((p) => p.selected)) {
    const ph = el('option', null, '— not set —');
    ph.value = '';
    ph.selected = true;
    pick.value = '';
    pick.append(ph);
  }
  for (const p of list) {
    const o = el('option', null, p.label + (p.keySet || !p.keyField ? '' : ' — no key yet'));
    o.value = p.backend;
    o.selected = !!p.selected;
    if (p.selected) pick.value = p.backend;   // the value, not just the option: the box reads it
    pick.append(o);
  }
  pick.disabled = !!K.busy[BUSY];
  pick.onchange = async () => {
    const backend = pick.value;
    if (!backend) return;              // the placeholder is not a choice
    K.busy[BUSY] = true;
    pick.disabled = true;
    try {
      const m = await post(route, { backend });
      const label = (list.find((p) => p.backend === backend) || {}).label || backend;
      // THE SERVER'S WORD for when it lands: the voice needs a restart, the microphone only a reload.
      const when = m && m.applies === 'reload' ? 'the game picks it up in a moment' : 'takes effect on the next game start';
      say(m && m.ok ? label + ' selected — ' + when
                    : 'could not switch: ' + ((m && m.error) || 'no answer'),
          m && m.ok ? 'ok' : 'bad');
      delete K.busy[BUSY];
      // THE ROWS FOLLOW THE CHOICE: which key is required changed, and so did the pills.
      await loadKeys();
    } catch (e) {
      delete K.busy[BUSY];
      say('could not switch: ' + String((e && e.message) || e), 'bad');
      pick.disabled = false;
    }
  };
  line.append(pick);
  row.append(line, out);
  return row;
}

// A setting that is not a credential — an address, a model id. Not renderRow's job: this one shows
// its value and needs no TEST.
function renderField(f) {
  // `optional` greys the row. Required-and-unset is the one state that must NOT be greyed: it is
  // what the gate is holding on.
  const row = el('div', 'setup-row' + (f.required ? '' : ' optional'));
  row.dataset.key = f.id;

  const head = el('div', 'setup-row-head');
  head.append(el('b', null, f.label), el('code', null, f.id));
  row.append(head);

  const out = el('div', 'setup-result');
  // THROUGH K.notes, not into the node: a save ends by reloading the status, which rebuilds every row
  // and threw this away one frame after it was written. Same bug K.notes was added for (see the note
  // on the state object above), which this row type had quietly re-introduced.
  const say = (text, cls) => {
    K.notes[f.id] = { text, cls: cls || '' };
    out.textContent = text;
    out.className = 'setup-result ' + (cls || '');
  };
  if (K.notes[f.id]) say(K.notes[f.id].text, K.notes[f.id].cls);

  // JOINED: the SAVE belongs to this box and no other, so it is drawn as part of it.
  const line = el('div', 'setup-line joined');
  const input = el('input');
  const secret = f.kind === 'secret';
  // A secret's saved value comes from api/keys/reveal, not from the status.
  const stored = secret ? (K.stored[f.id] || '') : null;
  input.type = 'text';
  input.className = 'setup-input';
  input.placeholder = f.hint || '';
  // SHOWN: a wrong address is the likeliest reason a local server says nothing, and you cannot check
  // one you cannot read.
  input.value = (secret ? stored : f.value) || '';
  input.spellcheck = false;
  const reveal = secret ? secretBox(input, f.id, stored) : null;

  const save = el('button', 'setup-btn', 'SAVE');
  // The lock lives in K.busy so a rebuild of this row puts the button back the way it was, rather
  // than handing an in-flight write a fresh clickable one.
  if (K.busy[f.id]) { save.disabled = true; input.disabled = true; }
  save.onclick = async () => {
    if (K.busy[f.id]) return;
    const value = input.value.trim();
    if (secret && value && value === stored) { say('already saved', 'dim'); return; }
    K.busy[f.id] = true;
    save.disabled = true;
    say('saving…', 'dim');
    try {
      const m = await post('api/keys', { id: f.id, value });
      say(m && m.ok ? (value ? 'saved' : 'cleared') + ' — takes effect on the next game start'
                    : 'could not save: ' + ((m && m.error) || 'no answer'),
          m && m.ok ? 'ok' : 'bad');
      if (m && m.ok) await loadKeys();
    } catch (e) {
      say('could not save: ' + String((e && e.message) || e), 'bad');
    } finally {
      delete K.busy[f.id];
      save.disabled = false;
    }
  };
  // Enter saves, because a one-box row with a button people do not press is a row that never saves.
  // Guarded: held Enter otherwise fired concurrent writes of the same field.
  input.onkeydown = (ev) => { if (ev.key === 'Enter' && !save.disabled) save.onclick(); };

  line.append(input);
  if (reveal) line.append(reveal);
  line.append(save);
  row.append(line, out);
  if (f.where) row.append(whereLink(f.where));

  // An unset model answers like a dead server, so the row says so before a restart is spent on it.
  if (f.id.endsWith('.model') && !f.set) {
    row.append(el('p', 'setup-why', 'Required: the route needs a model id, and an unset one answers '
                                  + 'like a server that is not running. Your server lists what it '
                                  + 'has loaded at /v1/models.'));
  }
  return row;
}

// WHICH MICROPHONE, from the devices the game itself can open (/api/stt/devices) -- not the browser's
// list, which is a different process asking a different question. "" is the Windows default.
function renderDeviceField(f) {
  const row = el('div', 'setup-row optional');
  row.dataset.key = f.id;
  const head = el('div', 'setup-row-head');
  head.append(el('b', null, f.label), el('code', null, f.id));
  row.append(head);

  const d = K.devices || {};
  const list = Array.isArray(d.devices) ? d.devices : [];
  if (d.error) row.append(el('p', 'setup-why', d.error));

  const pick = el('select');
  pick.className = 'setup-pick';
  const def = list.find((x) => x.isDefault);
  const add = (value, text) => {
    const o = el('option', null, text);
    o.value = value;
    o.selected = value === (f.value || '');
    pick.append(o);
  };
  add('', 'Windows default' + (def ? ' — ' + def.name : ''));
  for (const x of list) add(x.name, x.name);
  // A saved device that is not plugged in is still the setting: shown, and said so.
  if (f.value && !list.some((x) => x.name === f.value)) add(f.value, f.value + ' — not plugged in');
  pick.value = f.value || '';

  const out = el('div', 'setup-result');
  const say = (text, cls) => {
    K.notes[f.id] = { text, cls: cls || '' };
    out.textContent = text;
    out.className = 'setup-result ' + (cls || '');
  };
  if (K.notes[f.id]) say(K.notes[f.id].text, K.notes[f.id].cls);

  pick.disabled = !!K.busy[f.id];
  pick.onchange = async () => {
    K.busy[f.id] = true;
    pick.disabled = true;
    try {
      const m = await post('api/keys', { id: f.id, value: pick.value });
      // Every stt.* write reloads the game's config, which rebuilds its recogniser on this device.
      say(m && m.ok ? 'saved — the game reopens its microphone on it now; the check below uses the same one'
                    : 'could not save: ' + ((m && m.error) || 'no answer'),
          m && m.ok ? 'ok' : 'bad');
    } finally {
      delete K.busy[f.id];
      await loadKeys();
    }
  };
  const line = el('div', 'setup-line');
  line.append(pick);
  row.append(line, out);
  return row;
}

// WHICH WHISPER MODEL, from the engine's own list with each size. Saving one that is not on disk
// starts its download (docs/design/model-download.md §3); an old model is kept.
function renderModelField(f) {
  const row = el('div', 'setup-row' + (f.required ? '' : ' optional'));
  row.dataset.key = f.id;
  const head = el('div', 'setup-row-head');
  head.append(el('b', null, f.label), el('code', null, f.id));
  row.append(head);

  const list = Array.isArray(f.options) ? f.options : [];
  const pick = el('select');
  pick.className = 'setup-pick';
  const add = (value, text) => {
    const o = el('option', null, text);
    o.value = value;
    pick.append(o);
  };
  for (const m of list) add(m.name, m.name + ' — ' + m.mb + ' MB' + (m.onDisk ? ' · on disk' : ''));
  // A hand-placed model the engine does not list is still the setting.
  if (f.value && !list.some((m) => m.name === f.value)) add(f.value, f.value + ' — placed by hand');
  pick.value = f.value || '';

  const out = el('div', 'setup-result');
  const say = (text, cls) => {
    K.notes[f.id] = { text, cls: cls || '' };
    out.textContent = text;
    out.className = 'setup-result ' + (cls || '');
  };
  if (K.notes[f.id]) say(K.notes[f.id].text, K.notes[f.id].cls);

  pick.disabled = !!K.busy[f.id];
  pick.onchange = async () => {
    K.busy[f.id] = true;
    pick.disabled = true;
    const chosen = list.find((m) => m.name === pick.value);
    try {
      const m = await post('api/keys', { id: f.id, value: pick.value });
      say(!(m && m.ok) ? 'could not save: ' + ((m && m.error) || 'no answer')
          : chosen && !chosen.onDisk ? 'saved — the game downloads it now (' + chosen.mb + ' MB)'
          : 'saved — the game loads it now',
          m && m.ok ? 'ok' : 'bad');
    } finally {
      delete K.busy[f.id];
      await loadKeys();
    }
  };
  const line = el('div', 'setup-line');
  line.append(pick);
  row.append(line, out);
  return row;
}

// WHAT IS DOWNLOADING NOW, with one CANCEL for all of it.
function renderDownloads(downloads) {
  const id = 'stt:downloads';
  const row = el('div', 'setup-row');
  row.dataset.key = id;
  const head = el('div', 'setup-row-head');
  head.append(el('b', null, 'Downloading'));
  row.append(head);
  for (const d of downloads) row.append(el('p', 'setup-why', d.file + ': ' + d.progress));
  row.append(el('p', 'setup-why', 'Under MO2 the file lands in its overwrite folder; it can be moved into the mod afterwards.'));

  const cancel = el('button', 'setup-btn', 'CANCEL');
  cancel.disabled = !!K.busy[id];
  cancel.onclick = async () => {
    if (K.busy[id]) return;
    K.busy[id] = true;
    cancel.disabled = true;
    try { await post('api/stt/download/cancel', {}); }
    finally {
      delete K.busy[id];
      await loadKeys();
    }
  };
  const line = el('div', 'setup-line');
  line.append(cancel);
  row.append(line);
  return row;
}

// THE MICROPHONE CHECK: START records the way the game does, STOP sends it for transcription and
// shows what came back -- the waveform, the words, and the clip itself to play. State lives in K,
// because every answer ends in a re-render.
// The check's state as its section's pill: the one word that says whether the game can hear you.
function micPill(st) {
  const r = st.result;
  return st.recording ? { text: 'recording', cls: 'ok' }
    : r && r.transcript !== undefined && r.ok ? { text: 'heard you', cls: 'good' }
    : r && r.silent ? { text: 'silent', cls: 'bad' }
    : r || st.error ? { text: 'failed', cls: 'bad' }
    : { text: 'not checked', cls: 'dim' };
}

function renderMicCheck() {
  const id = 'stt:check';
  const st = K.micCheck || {};
  const r = st.result;
  // A PANEL OF ITS OWN inside the section: it is an action on the settings above, not one of them.
  const row = el('div', 'setup-row setup-check');
  row.dataset.key = id;
  const top = el('div', 'setup-check-top');
  const text = el('div', 'setup-check-text');
  text.append(el('b', null, 'Check the microphone'),
              el('p', 'setup-why',
                 'Records from the microphone above exactly as the game does, then sends it to the '
               + 'transcription service. START, say something with a name or two in it, STOP. '
               + 'One short, billed request; silence is never sent.'));
  const btns = el('div', 'setup-check-btns');
  const start = el('button', 'go hot', 'START');
  start.type = 'button';
  const stop = el('button', 'go', 'STOP');
  stop.type = 'button';
  start.disabled = !!st.recording || !!K.busy[id];
  stop.disabled = !st.recording || !!K.busy[id];
  btns.append(start, stop);
  top.append(text, btns);
  row.append(top);

  const out = el('div', 'setup-out');
  row.append(out);
  const say = (text, cls) => out.append(el('div', 'msg ' + cls, text));
  if (st.note) say(st.note, st.recording ? 'dim' : 'bad');
  if (st.recording) say('recording from ' + (st.device || 'the microphone') + ' … press STOP', 'ok');
  if (st.error) say(st.error, 'bad');
  if (r) paintMicResult(out, r);

  start.onclick = async () => {
    K.busy[id] = true;
    K.micCheck = { note: 'opening the microphone…', recording: false };
    renderKeys();
    try {
      const m = await post('api/stt/check/start', {});
      K.micCheck = m && m.ok ? { recording: true, device: m.device, note: m.note }
                             : { error: 'could not start: ' + ((m && m.error) || 'no answer') };
    } finally {
      delete K.busy[id];
      renderKeys();
    }
  };
  stop.onclick = async () => {
    K.busy[id] = true;
    K.micCheck = { ...st, recording: false, note: 'sending it for transcription…' };
    renderKeys();
    try {
      const m = await post('api/stt/check/stop', {});
      K.micCheck = (m && m.waveform) ? { result: m }
                                     : { error: (m && m.error) || 'no answer' };
    } finally {
      delete K.busy[id];
      renderKeys();
    }
  };
  return row;
}

// What one check came back with. The waveform first, because a flat line answers "is the mic dead"
// before anything else is read.
function paintMicResult(out, m) {
  // Which check judged it: Silero's speech segments, or the loudness floor when there is no VAD.
  const gate = m.gate === 'silero'
    ? ' · silero: ' + (m.segments || 0) + ' segment(s), ' + (m.speechSec || 0) + ' s of speech'
    : (m.gate ? ' · checked by ' + (m.gate === 'rms' ? 'loudness' : m.gate) : '');
  out.append(el('div', 'msg dim', (m.device || 'microphone') + ' · ' + (m.seconds || 0) + ' s · rms '
                                + (m.rms || 0) + gate + (m.capped ? ' · stopped at the cap' : '')));
  const wave = el('div', 'setup-wave');
  for (const v of (Array.isArray(m.waveform) ? m.waveform : [])) {
    const bar = el('span', 'bar');
    bar.style.height = Math.max(2, Math.round(Number(v) * 100)) + '%';
    wave.append(bar);
  }
  out.append(wave);
  if (m.silent) out.append(el('div', 'msg bad', m.note || 'silent'));
  if (typeof m.transcript === 'string') {
    out.append(el('pre', 'setup-answer', m.transcript || '(the service heard no words)'));
    out.append(el('div', 'msg dim', Math.round(m.ms || 0) + ' ms · ' + (m.model || '')));
  }
  if (!m.ok && m.error) out.append(el('div', 'msg bad', m.error));
  // Played on demand, not automatically: it is your own voice.
  pushAudio((n) => out.append(n), { ...m, text: m.transcript || '' }, false);
}

// One credential: what it is, whether the config needs it, a box to paste into, and the button that
// spends a real call to prove it. The result area is per row because the two providers fail
// differently and a shared one would overwrite the answer you were reading.
function renderRow(key) {
  const row = el('div', 'setup-row' + (key.required ? '' : ' optional'));
  row.dataset.key = key.id;

  const head = el('div', 'setup-row-head');
  head.append(el('b', null, key.label), el('code', null, key.id));
  // WHAT THE TEST BUTTON IS ABOUT TO TALK TO. Half of "why does my key not work" is a key that is
  // fine and a stale model id, so the thing being called is named next to the box. /api/keys has
  // always sent these; until now nothing rendered them and the server's own comment said otherwise.
  // THE ROW'S OWN VOICE, not the selected service's: each service has its own default, and showing
  // Inworld's "Ashley" beside an ElevenLabs key is the exact mismatch this chip exists to catch.
  // `key.voice` is absent on a DLL from before the per-service rows; the old field answers then.
  const target = key.provider === 'llm'
    ? (K.status && K.status.llm && K.status.llm.model)
    : (key.voice || (K.status && K.status.tts && K.status.tts.voice));
  if (target) head.append(el('code', 'setup-target', target));
  // The row's state is its SECTION's pill (renderKeys), one per service, where the eye lands first.
  row.append(head);

  // THE REASON, ALWAYS. This is the sentence that turns "some key is missing" into something a
  // person can act on -- it names the setting that caused the requirement, in that setting's words.
  row.append(el('p', 'setup-why', key.why || ''));

  const line = el('div', 'setup-line');
  const input = el('input');
  // THE SAVED KEY, masked until SHOW. Replacing it is pasting over it.
  const stored = K.stored[key.id] || '';
  input.spellcheck = false;
  input.value = stored;
  input.placeholder = key.set ? 'paste a new key to replace the stored one…' : 'paste your key…';
  line.append(input, secretBox(input, key.id, stored));

  const save = el('button', 'go', 'SAVE');
  save.type = 'button';
  line.append(save);

  // The one filled button on the row: proving the key is what this row is for.
  const test = el('button', 'go primary', 'TEST');
  test.type = 'button';
  line.append(test);
  row.append(line);

  // WHAT TO ASK, optional. The canned line proves the credential; typing your own is what makes the
  // answer convincing, which is the actual job of this button -- an answer you chose the question
  // for cannot be a cached or canned reply. Empty falls back to the server's default.
  const probe = el('input');
  probe.type = 'text';
  probe.className = 'setup-probe';
  probe.placeholder = key.provider === 'llm'
    ? 'optional: what to ask the model…'
    : 'optional: what to have them say…';
  row.append(probe);

  const out = el('div', 'setup-out');
  row.append(out);
  // Put back whatever this key last answered AND whatever it last said. Without these, the status
  // refresh that every save and every test ends with silently erases both.
  if (K.results[key.id]) renderResult(out, key, K.results[key.id], false);
  else paintNote(out, key);

  if (key.where) row.append(whereLink(key.where));
  if (key.how) row.append(el('p', 'setup-why', key.how));

  // The lock is recorded in K.busy FIRST, so a rebuild of this row (below) puts the buttons back
  // the way they were rather than handing a live call a fresh, clickable set.
  const busy = (on) => {
    if (on) K.busy[key.id] = true; else delete K.busy[key.id];
    save.disabled = on; test.disabled = on; input.disabled = on; probe.disabled = on;
  };
  if (K.busy[key.id]) { save.disabled = true; test.disabled = true; input.disabled = true; probe.disabled = true; }

  const say = (text, cls) => {
    K.notes[key.id] = { text, cls: cls || '' };
    paintNote(out, key);
  };

  // Returns true when there is nothing left to save. An empty box, or the saved key untouched, is not
  // an error: it means "test what is already stored", the point of the button on a second visit.
  async function saveIfTyped() {
    const value = input.value;
    if (!value || value === stored) return true;
    const m = await post('api/keys', { id: key.id, value });
    if (!m.ok) { say(m.error || 'the mod refused that', 'bad'); return false; }
    // THE LAST RESULT IS DROPPED, because it is about a DIFFERENT KEY now. Without this the row
    // showed "llm.api_key is empty" in red directly under a pill reading SET · 34 CHARS -- the
    // screen contradicting itself about the one fact it exists to report. Seen in a browser the
    // moment the persistence above started working.
    delete K.results[key.id];
    return true;
  }

  // BOTH HANDLERS RELEASE THE LOCK IN A `finally`. Without it a fetch that REJECTS -- the DLL gone,
  // or the browser out of connections (AGENTS.md hazard 10) -- left the row disabled forever with
  // the typed key stranded in a dead box and nothing on screen saying why. Only F5 recovered, and
  // the cause was an unhandled rejection in a console nobody has open.
  save.onclick = async () => {
    if (!input.value) { say('nothing typed. Paste a key first', 'dim'); return; }
    if (input.value === stored) { say('already saved', 'dim'); return; }
    busy(true);
    try {
      if (await saveIfTyped()) { say('saved', 'ok'); await loadKeys(); }
    } finally {
      busy(false);
    }
  };

  test.onclick = async () => {
    busy(true);
    try {
      // SAVE FIRST when the box has something in it. Testing the stored key while a different one
      // sits unsaved in the box is the single most confusing thing this screen could do.
      if (!(await saveIfTyped())) return;
      // THE SERVICE THIS ROW IS FOR, named rather than assumed: the row carries its own provider,
      // so pressing TEST beside a key says which account is about to be called -- and calls it.
      const svc = (K.status && K.status.tts && Array.isArray(K.status.tts.providers)
                    && (K.status.tts.providers.find((p) => p.backend === key.provider) || {}).label)
                  || 'the voice service';
      say('calling ' + (key.provider === 'llm' ? 'the model' : svc) + '…', 'dim');
      const m = await post('api/keys/test', { provider: key.provider, text: probe.value });
      renderResult(out, key, m, true);
      // The pill and the verdict have to catch up -- an auto-saved key just changed both. The row
      // this result sits in is rebuilt by that call; K.results carries the answer across it.
      await loadKeys();
    } finally {
      busy(false);
    }
  };

  return row;
}

// WHAT CAME BACK, shown as itself. The point of the button is that the user reads a real answer from
// a real provider -- a green tick would prove nothing they could not get from a spinner.
//
// `fresh` is false when this is a repaint after a re-render: the answer is redrawn, but the audio
// must not play itself again every time the status refreshes.
function renderResult(out, key, m, fresh) {
  if (fresh) {
    K.results[key.id] = m;
    // The answer replaces "calling the model…", which has served its purpose the moment one arrives.
    delete K.notes[key.id];
  }
  // ITS OWN NODE, not the whole of `out`. The transient note lives in there too, and clearing the
  // container wholesale is what made these two erase each other.
  let host = out.querySelector('.setup-result');
  if (!host) { host = el('div', 'setup-result'); out.prepend(host); }
  host.textContent = '';
  const push = (n) => host.append(n);
  if (!m || !m.ok) {
    push(el('div', 'msg bad', (m && m.error) || 'no answer'));
    // A PARTIAL ANSWER IS STILL AN ANSWER: the local-server test reports each step, and the audio it
    // did manage is the most useful thing on the screen when a later step failed.
    pushSteps(push, m);
    pushAudio(push, m, fresh);
    paintNote(out, key);
    return;
  }
  // THE GREEN TICK IS THE VERDICT; the text under it is the evidence. Both, always -- a marker with
  // no answer is a claim, and an answer with no marker makes you read a paragraph to find out
  // whether it worked.
  const head = el('div', 'msg good');
  head.append(el('span', 'tick', '✓'));
  head.append(document.createTextNode(
    ' ' + (m.provider === 'tts' ? 'speaks' : 'answers') + ' · ' +
    Math.round(m.ms || 0) + ' ms · ' + (m.model || m.voiceId || '')));
  push(head);

  if (m.provider === 'llm') {
    // An empty answer is still a PASSING key and the server says so in `note` -- printing an empty
    // box under a green tick would send someone off to re-paste a credential that is fine.
    if (m.text) push(el('pre', 'setup-answer', m.text));
    if (m.note) push(el('div', 'msg dim', m.note));
    paintNote(out, key);
    return;
  }

  pushSteps(push, m);
  pushAudio(push, m, fresh);
  paintNote(out, key);
}

// THE TEST BUTTON FOR A SERVICE WITH NO KEY, which had none because the button lives on the key row.
// Same machinery minus the parts that only mean something around a credential; the state is keyed on
// the provider id, which no key row uses.
function renderProviderTest(chosen) {
  const key = { id: 'provider:' + chosen.backend, provider: chosen.backend, label: chosen.label };
  // THE SAME SHAPE AS EVERY OTHER ROW, and carrying its own key: a row nothing can select is a row
  // no test can reach, which is how this button shipped unchecked in the first place.
  const row = el('div', 'setup-row optional');
  row.dataset.key = key.id;
  const head = el('div', 'setup-row-head');
  head.append(el('b', null, 'Check ' + (chosen.label || chosen.backend)));
  const last = K.results[key.id];
  head.append(el('span', 'pill ' + (last && last.ok ? 'good' : 'dim'),
                 last && last.ok ? 'answered' : 'not checked'));
  row.append(head);
  row.append(el('p', 'setup-why',
                'Asks the server to list a voice, take a reference recording and speak with it. '
              + 'Nothing is billed and no voice of yours is touched.'));

  const line = el('div', 'setup-line');
  const probe = el('input');
  probe.type = 'text';
  probe.className = 'setup-probe';
  probe.placeholder = 'optional: what to have them say…';
  line.append(probe);
  const test = el('button', 'go', 'TEST');
  test.type = 'button';
  line.append(test);
  row.append(line);

  const out = el('div', 'setup-out');
  row.append(out);
  if (K.results[key.id]) renderResult(out, key, K.results[key.id], false);
  else paintNote(out, key);

  if (K.busy[key.id]) { test.disabled = true; probe.disabled = true; }
  test.onclick = async () => {
    K.busy[key.id] = true;
    test.disabled = true; probe.disabled = true;
    K.notes[key.id] = { text: 'asking ' + (chosen.label || chosen.backend) + '…', cls: 'dim' };
    paintNote(out, key);
    try {
      const m = await post('api/keys/test', { provider: chosen.backend, text: probe.value });
      renderResult(out, key, m, true);
    } finally {
      delete K.busy[key.id];
      test.disabled = false; probe.disabled = false;
    }
  };
  return row;
}

// A local server's test is several steps that fail independently -- listing works while cloning does
// not -- and one error line would name only the first. Absent on every other provider.
function pushSteps(push, m) {
  if (!m || !Array.isArray(m.steps)) return;
  const box = el('div', 'setup-steps');
  for (const s of m.steps) {
    const r = el('div', 'msg ' + (s && s.ok ? 'dim' : 'bad'));
    r.append(el('span', 'tick', s && s.ok ? '✓' : '✗'));
    r.append(document.createTextNode(' ' + String((s && s.step) || '') +
                                     (s && s.note ? ' — ' + s.note : '')));
    box.append(r);
  }
  push(box);
}

function pushAudio(push, m, fresh) {
  if (!m || !m.audioB64) return;
  const a = document.createElement('audio');
  a.controls = true;
  // The mime comes from the DLL sniffing the bytes, but it lands inside a URL, so anything but a
  // plain audio type is refused rather than concatenated. A `data:` whose type we did not choose
  // is the one place a value from off-machine could change what the browser does with it.
  const mime = /^audio\/[a-z0-9.+-]+$/i.test(String(m.mime || '')) ? m.mime : 'audio/mpeg';
  a.src = 'data:' + mime + ';base64,' + String(m.audioB64).replace(/[^A-Za-z0-9+/=]/g, '');
  push(a);
  push(el('div', 'msg dim', (m.bytes || 0) + ' bytes · "' + (m.text || '') + '"'));
  // A click started this, so autoplay is allowed. Failing to play is not a failure of the key.
  // Only on the FRESH render: a repaint must not restart the audio behind you.
  if (fresh) {
    const p = a.play();
    if (p && p.catch) p.catch(() => {});
  }
}

// A NUMBERED CARD: "01 · LANGUAGE MODEL" and its state on one line, the rows beneath.
function section(num, title, pill, rows) {
  const s = el('section', 'setup-section');
  const head = el('div', 'setup-section-head');
  head.append(el('span', 'setup-section-title', num + ' · ' + title));
  if (pill) head.append(el('span', 'pill ' + pill.cls, pill.text));
  const body = el('div', 'setup-section-body');
  body.append(...rows);
  s.append(head, body);
  return s;
}

export function renderKeys() {
  paintKeys();
}

// THE THREE SERVICE CARDS, each built from K.status alone, so the wizard draws the very same card
// one per page (docs/design/first-run-tutorial.md §2.1). Null when the status cannot say.
export function llmSection() {
  const llmKeys = K.status.keys.filter((k) => k.provider === 'llm');
  const llmPill = llmKeys.length ? rowState(llmKeys[0], K.results[llmKeys[0].id]) : null;
  return section('01', 'Language model', llmPill, llmKeys.map(renderRow));
}

export function voiceSection() {
  // Only the CHOSEN service's fields follow -- listing all of them asks for credentials that two
  // silent services do not need, and for a key where a local server wants an address. What is not
  // shown is not cleared: it stays on disk, so switching back finds it still set.
  const tts  = K.status.tts || {};
  const list = Array.isArray(tts.providers) ? tts.providers : [];
  const chosen = list.find((p) => p.selected) || null;
  const voiceRows = [renderVoicePicker(tts)];
  // No list is an older DLL, which cannot say what speaks: no pill rather than a guess.
  let voicePill = !list.length ? null
    : { text: tts.unknown ? 'not set' : 'subtitles only', cls: tts.unknown ? 'bad' : 'dim' };
  if (chosen && chosen.backend !== 'none') {
    // A service whose key IS its configuration gets the key row, with its TEST button. One that
    // declares fields draws those instead -- including its key, when it has an optional one.
    if (chosen.needsKey !== false) {
      const keyRow = K.status.keys.find((k) => k.id === chosen.keyField);
      if (keyRow) {
        voiceRows.push(renderRow(keyRow));
        voicePill = rowState(keyRow, K.results[keyRow.id]);
      }
    }
    for (const f of (chosen.fields || [])) voiceRows.push(renderField(f));
    // An address and a model id are easier to get wrong than a pasted key, so the service with no
    // key row is the one that most needs proving.
    if (chosen.needsKey === false) {
      voiceRows.push(renderProviderTest(chosen));
      const last = K.results['provider:' + chosen.backend];
      voicePill = last && last.ok ? { text: 'answered', cls: 'good' } : { text: 'not checked', cls: 'dim' };
    }
  }
  return section('02', 'Voice out', voicePill, voiceRows);
}

export function micSection() {
  // The four short settings share a grid; the device and the check are wide, because their text is.
  const stt = K.status.stt;
  if (!stt) return null;
  const micRows = [renderSttPicker(stt)];
  const listen = (Array.isArray(stt.providers) ? stt.providers : []).find((p) => p.selected);
  let micState = { text: stt.backend === 'none' ? 'off' : 'not set', cls: stt.backend === 'none' ? 'dim' : 'bad' };
  if (listen && listen.backend !== 'none') {
    const grid = el('div', 'setup-grid');
    const wide = [];
    for (const f of (listen.fields || [])) {
      if (f.kind === 'device') wide.push(renderDeviceField(f));
      else if (f.kind === 'model') wide.push(renderModelField(f));
      else grid.append(renderField(f));
    }
    if (Array.isArray(stt.downloads) && stt.downloads.length) wide.unshift(renderDownloads(stt.downloads));
    micRows.push(grid, ...wide, renderMicCheck());
    micState = micPill(K.micCheck || {});
  }
  return section('03', 'Microphone in', micState, micRows);
}

function paintKeys() {
  const host = $('setup-rows');
  if (!host) return;
  const known = !!(K.status && Array.isArray(K.status.keys));
  host.textContent = '';

  // The wizard's page, which draws its own RETRY on a page that needs the status.
  if (typeof K.page === 'function') K.page(host);
  else if (!known) {
    // NO STATUS MEANS NO ROWS, AND A WAY OUT OF THAT. Returning early here left whatever was last
    // drawn on screen: a failed reload showed SET and VERIFIED pills under a lede reading "could not
    // read the key status", and a failed FIRST load showed a gated modal with no boxes to type into
    // and no retry short of F5.
    const retry = el('button', 'setup-retry', 'RETRY');
    retry.type = 'button';
    retry.onclick = () => loadKeys();
    host.append(el('p', 'setup-why', 'The mod did not answer with a key status. It may still be '
                                   + 'loading a save.'), retry);
  } else {
    // THE MODEL FIRST, THEN WHO SPEAKS, THEN WHO LISTENS: an install with no voice still plays, with
    // subtitles. One card per service, each with the one word that says whether it is ready.
    if (installNeedsCard(K.install)) host.append(installSection(K.install));
    host.append(llmSection(), voiceSection());
    const mic = micSection();
    if (mic) host.append(mic);
  }

  if (!known) {
    K.gated = true;
    paintFoot(verdictFor(null));
    applyGate();
    return;
  }

  const s = K.status;
  const lede = $('setup-lede');
  if (lede && !K.page) {
    // The rows below already say what each key is for and why it is required, and the footer says
    // what is still missing. A paragraph restating that is three ways of saying one thing.
    lede.textContent = s.ready
      ? 'Everything this install needs is set. Test either one to hear it answer.'
      : 'First boot. Set up your API keys.';
  }

  const v = verdictFor(s);
  K.gated = v.gated;
  paintFoot(v);
  applyGate();
}

// The verdict line and the close button, which must always agree about whether you may leave. Both
// paths into this screen -- a normal render and the could-not-read one -- go through here, because
// the version where the error path painted its own half drifted immediately.
function paintFoot(v) {
  const verdict = $('setup-verdict');
  if (verdict) {
    verdict.textContent = v.gated ? v.text + ' · hold SKIP to go in anyway' : v.text;
    verdict.className = 'setup-verdict ' + (v.gated ? 'bad' : 'ok');
  }
  // NEVER DISABLED. A dead button with no explanation is how a gate becomes something people force
  // their way past by deleting it -- and somebody who knows their install is fine has to be able to
  // get in. It costs a HOLD instead (see HOLD_MS), which a reflex click cannot produce.
  const close = $('setup-close');
  if (close) {
    close.disabled = false;
    close.textContent = v.gated ? 'HOLD TO SKIP' : 'CLOSE';
    close.classList.toggle('skip', v.gated);
  }
}

// The tabs are hidden only while the gate is BOTH unsatisfied and up. Tying it to the verdict alone
// meant that skipping past the gate left the rail empty with the modal gone -- tabs vanished, with
// nothing on screen to explain it.
function applyGate() {
  document.body.classList.toggle('gated', !!(K.open && K.gated));
}

// ---------------------------------------------------------------------------
// leaving: a click when satisfied, a deliberate hold when not
// ---------------------------------------------------------------------------

let holdTimer = null;

export function startHold() {
  cancelHold();
  const close = $('setup-close');
  if (close) close.classList.add('holding');
  holdTimer = setTimeout(finishHold, HOLD_MS);
}

export function cancelHold() {
  if (holdTimer) { clearTimeout(holdTimer); holdTimer = null; }
  const close = $('setup-close');
  if (close) close.classList.remove('holding');
}

// The hold completed: leave, keys or no keys.
export function finishHold() {
  cancelHold();
  closeSetup();
}

function wireClose() {
  const close = $('setup-close');
  if (!close) return;
  close.onclick = () => { if (!K.gated) closeSetup(); };   // satisfied: an ordinary button
  close.onpointerdown  = () => { if (K.gated) startHold(); };
  close.onpointerup    = cancelHold;
  close.onpointerleave = cancelHold;
  close.onpointercancel = cancelHold;

  // THE KEYBOARD HALF, and it is not a nicety: Enter and Space on a <button> fire `click`, which
  // returns early while gated. Without these a keyboard-only or screen-reader user on a keyless
  // install could not leave the modal at all -- the pointer was the only way out of a dialog that
  // covers the whole page.
  //
  // preventDefault stops the browser ALSO synthesizing a click on release, which would otherwise
  // arrive after the hold completed and re-enter the handler on a closed gate.
  close.onkeydown = (e) => {
    if (e.key !== 'Enter' && e.key !== ' ' && e.key !== 'Spacebar') return;
    e.preventDefault();
    if (e.repeat) return;                 // auto-repeat must not restart the timer
    if (K.gated) startHold(); else closeSetup();
  };
  close.onkeyup = (e) => {
    if (e.key === 'Enter' || e.key === ' ' || e.key === 'Spacebar') { e.preventDefault(); cancelHold(); }
  };
}

// ---------------------------------------------------------------------------
// lifecycle
// ---------------------------------------------------------------------------

export function mount() {
  if (K.mounted) return;
  const host = $('setup-overlay');
  if (!host) return;
  host.innerHTML = MARKUP;   // our own static markup, authored above
  K.mounted = true;
  wireClose();
}

// `fromPoll`: the 1 Hz re-read. It repaints only when the answer changed and nobody is typing in the
// overlay -- every repaint rebuilds the inputs, so a poll would wipe a half-typed key each second.
export async function loadKeys(fromPoll) {
  try {
    K.status = await getJSON('api/keys');
    // The saved keys for the boxes. A DLL without the route answers {ok:false}: the boxes stay empty.
    const rv = await post('api/keys/reveal', {});
    K.stored = rv && rv.ok && rv.keys && typeof rv.keys === 'object' ? rv.keys : {};
    // An older DLL has no /api/install: kept as an answer, not printed, and the keys still draw.
    try { K.install = await getJSON('api/install'); K.installWhy = ''; }
    catch (e) { K.install = null; K.installWhy = String((e && e.message) || e); }
    // The devices the GAME can open, for the microphone list -- only once the mic is on.
    // A failure is its own answer in that row; it must not take the key status down with it.
    const listen = K.status && K.status.stt && Array.isArray(K.status.stt.providers)
      && K.status.stt.providers.find((p) => p.selected);
    if (listen && listen.backend !== 'none') {
      try { K.devices = await getJSON('api/stt/devices'); }
      catch (e) { K.devices = { devices: [], error: 'could not list microphones: ' + String((e && e.message) || e) }; }
    }
  } catch (e) {
    // A gate that cannot read its own status must stay SHUT and say so. Falling open would drop
    // someone into a panel whose every tab is about to fail for a reason this screen knows.
    K.status = null;
    const lede = $('setup-lede');
    if (lede) lede.textContent = 'Could not read the key status: ' + String((e && e.message) || e);
    // THROUGH THE SAME RENDER, which is what replaces the rows with a retry. The version that
    // painted only the lede and the button left the previous rows on screen: SET and VERIFIED pills
    // sitting under a line saying the status could not be read.
    renderKeys();
    return null;
  }
  const seen = JSON.stringify([K.status, K.install, K.installWhy, K.devices, K.stored]);
  const active = document.activeElement;
  const typing = !!(active && active.closest && active.closest('#setup-overlay')
                    && /^(INPUT|SELECT|TEXTAREA)$/.test(active.tagName));
  const deferred = !!fromPoll && seen !== K.painted && typing;
  if (!fromPoll || (seen !== K.painted && !typing)) {
    K.painted = seen;
    renderKeys();
  }
  // A MODEL DOWNLOADING, whisper starting, or a save the game has not picked up yet: read it again.
  const stt = K.status && K.status.stt;
  const moving = stt && (stt.pending || (Array.isArray(stt.downloads) && stt.downloads.length)
                         || /Starting: |starts when the game picks up/.test(stt.why || ''));
  clearTimeout(K.pollTimer);
  if ((moving || deferred) && K.open) K.pollTimer = setTimeout(() => { if (K.open) loadKeys(true); }, 1000);
  return K.status;
}

export function openSetup() {
  mount();
  // LAST WEEK'S ANSWER IS NOT THIS VISIT'S. The switch note has no key row to be cleared with, so
  // without this, reopening the screen still reads "ElevenLabs selected" from whenever that was.
  K.voiceNote = null;
  K.sttNote = null;
  const host = $('setup-overlay');
  if (host) host.hidden = false;
  K.open = true;
  K.dismissed = false;   // asked for deliberately; boot()'s late answer may reopen it again later
  applyGate();
  return loadKeys();
}

export function closeSetup() {
  cancelHold();          // a hold that completed, or a close from elsewhere, must not leave a timer
  const host = $('setup-overlay');
  if (host) host.hidden = true;
  K.open = false;
  K.dismissed = true;    // boot()'s un-awaited status must not reopen what you just left
  K.shown = {};          // a revealed key does not stay revealed for the next visit
  applyGate();           // the rail comes back, whether the gate was satisfied or skipped
  // The Settings tab draws `set / not set` for each secret from its own cached schema, so a key
  // changed here leaves that row stale until the tab is reopened. app.js wires this.
  if (typeof K.onClosed === 'function') K.onClosed();
}

// Called once at boot. Reads the status into the HIDDEN overlay first and only then decides whether
// to show it -- opening and immediately closing would flash a modal in the face of every install
// that is already configured, which is most of them. `firstRun`: the wizard was never finished, so it
// opens whatever the keys say.
export async function boot(firstRun) {
  mount();
  const s = await loadKeys();
  // K.dismissed, because this fetch is NOT awaited by app.js. On a DLL busy with a load screen the
  // answer can arrive after the user has already opened the gate by hand, held SKIP for 1.2 s and
  // left -- and this would then reopen the modal underneath them.
  if ((firstRun || !s || !s.ready || installNeedsCard(K.install)) && !K.dismissed) {
    const host = $('setup-overlay');
    if (host) host.hidden = false;
    K.open = true;
    applyGate();
  }
  return s;
}
