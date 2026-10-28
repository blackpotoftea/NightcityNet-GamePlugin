// tutorial.js — the setup wizard, drawn inside the SETUP overlay (views/setup.js): one setting per
// page, controls on the left, a picture or clip on the right, NEXT only once the page's setting really
// works. docs/design/first-run-tutorial.md §2.
//
// setup.js owns the overlay, the key gate and the service cards; this module is its K.page, called
// on every repaint, so a save, a test or a mic check redraws the page that shows it.
// The rules for each page live in tutorial/steps.js, which has no DOM and is tested on its own.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';
import * as Setup from './setup.js';
import { STEPS, HOTKEYS, FEATURES, TOUR_ANSWERED, mediaFor, inputHas, inputWith } from '../tutorial/steps.js';
import { startTour } from '../tutorial/tour.js';
import { noteVoPermission } from './vo-permission.js';

export const T = {
  cfg: null,        // { done, step, adult_ok, input, adult } from /api/config
  cfgErr: '',
  sys: null,        // /api/system: only its advice is used, to pick the microphone; never shown
  sysP: null,       // ...fetched once at install: the scan takes seconds, and a click must not wait on it
  busy: false,      // a talk toggle is being saved: the buttons ignore clicks meanwhile
  step: 0,
  slides: { slot: '', i: 0 },   // the right panel's slide, kept across repaints
  shown: new Set(),             // slots whose screenshots the player unveiled
  feature: FEATURES[0].id,      // the features page's pick
  note: '',        // one line under the page: a failed write
};

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
}

function render() { Setup.renderKeys(); }

// ---------------------------------------------------------------------------
// config: the tutorial block and content.adult_content
// ---------------------------------------------------------------------------

export async function loadCfg() {
  try {
    const schema = await getJSON('api/config');
    const val = (id) => {
      for (const s of schema.sections || []) for (const f of s.fields || []) if (f.id === id) return f.value;
      return undefined;
    };
    T.cfg = {
      done: val('tutorial.done'), step: val('tutorial.step'),
      adult_ok: val('tutorial.adult_ok') || '', input: val('tutorial.input') || '',
      adult: !!val('content.adult_content'),
      consent: val('telemetry.consent') || '',
      vo_permission: val('voices.vo_permission') || '',
    };
    T.cfgErr = T.cfg.done === undefined ? 'this install has no tutorial block in config.defaults.json' : '';
  } catch (e) {
    T.cfg = null;
    T.cfgErr = 'could not read the settings: ' + String((e && e.message) || e);
  }
  return T.cfg;
}

async function setCfg(id, value) {
  let m;
  try { m = await postJSON('api/set', { id, value }); }
  catch (e) { m = { ok: false, error: String((e && e.message) || e) }; }
  if (!m || !m.ok) T.note = 'could not save ' + id + ': ' + ((m && m.error) || 'no answer');
  return !!(m && m.ok);
}

async function loadSystem() {
  try { T.sys = await getJSON('api/system'); }
  catch (e) { T.sys = null; }
}

// ---------------------------------------------------------------------------
// the pages
// ---------------------------------------------------------------------------

function choice(label, on, onclick) {
  const b = el('button', 'tut-choice' + (on ? ' on' : ''), label);
  b.type = 'button';
  b.onclick = onclick;
  return b;
}

function block(title, ...children) {
  const s = el('section', 'tut-block');
  s.append(el('h3', null, title), ...children);
  return s;
}

// The wizard's settings are read at install; a failed read is retried here, beside the keys.
async function retryAll() {
  if (!T.cfg) await loadCfg();
  await Setup.loadKeys();
}

// The pages that read or write the tutorial block show nothing but the error and RETRY without it.
function needsCfg(host) {
  if (T.cfg) return false;
  const retry = el('button', 'tut-btn', 'RETRY');
  retry.type = 'button';
  retry.onclick = () => retryAll();
  host.append(retry);
  return true;
}

function needsStatus(host) {
  if (Setup.K.status && Array.isArray(Setup.K.status.keys)) return false;
  const retry = el('button', 'tut-btn', 'RETRY');
  retry.type = 'button';
  retry.onclick = () => retryAll();
  host.append(el('p', 'tut-why bad', 'The mod did not answer with its settings. It may still be loading a save.'), retry);
  return true;
}

function servicePage(host, build) {
  if (needsStatus(host)) return;
  const card = build();
  if (card) host.append(card);
}

function welcomePage(host) {
  const list = el('ul', 'tut-list');
  for (const line of ['Language model: the AI that thinks and talks for every NPC.',
                      'Voice: who speaks their lines out loud.',
                      'How you talk: type, or use your microphone.'])
    list.append(el('li', null, line));
  host.append(block('What this sets up', list),
              el('p', 'tut-why', 'Each step unlocks NEXT once its setting works. You can come back any time with SETUP.'));
}

async function post(path, body) {
  try { return await postJSON(path, body); }
  catch (e) { return { ok: false, error: String((e && e.message) || e) }; }
}

// THE MICROPHONE IS PICKED FOR THIS PC from /api/system's advice; the reading itself stays internal.
async function switchMic(on) {
  const stt = Setup.K.status && Setup.K.status.stt;
  if (!stt || (stt.backend !== 'none') === on) return;
  let m;
  if (on) {
    await T.sysP;
    const a = T.sys && T.sys.advice && T.sys.advice.mic;
    const pick = a && (a.pick === 'local' || a.pick === 'cloud') ? a.pick : 'cloud';
    m = await post('api/keys/stt', { backend: pick });
    if (m && m.ok && pick === 'local' && a && a.model) m = await post('api/keys', { id: 'stt.local_model', value: a.model });
  } else {
    m = await post('api/keys/stt', { backend: 'none' });
  }
  if (!m || !m.ok) T.note = 'could not switch the microphone ' + (on ? 'on' : 'off') + ': ' + ((m && m.error) || 'no answer');
}

// Shown at once, saved behind it; a second click while saving is ignored rather than queued.
async function toggleWay(way) {
  if (T.busy || !T.cfg) return;
  const before = T.cfg.input;
  const after = inputWith(before, way, !inputHas(before, way));
  T.busy = true;
  T.note = '';
  T.cfg.input = after;
  render();
  try {
    if (!(await setCfg('tutorial.input', after))) T.cfg.input = before;
    else if (way === 'mic') await switchMic(inputHas(after, 'mic'));
  } finally {
    T.busy = false;
    await Setup.loadKeys();
  }
}

function hotkey(id) {
  const h = HOTKEYS.find((x) => x.id === id);
  const p = el('p', 'tut-why');
  p.append('In the game, press ', el('b', null, h.label), '. ' + h.what + ' Set it in Bindings → NightCityNet.');
  return p;
}

// Every key of ours is set in CET's menu, whose own key a player may never have picked.
function keysBlock() {
  const p = el('p', 'tut-why');
  p.append('Open the Cyber Engine Tweaks menu with the key you gave it on first start (if you never set one, '
           + 'it asks the next time you launch the game). Then go to ', el('b', null, 'Bindings → NightCityNet'),
           ' and set the keys below.');
  return block('Your keys are set in the CET menu', p);
}

function talkPage(host) {
  if (needsCfg(host)) return;
  host.append(keysBlock());
  const input = T.cfg && T.cfg.input;
  const pick = el('div', 'tut-choices');
  const kb  = choice('Keyboard: I type', inputHas(input, 'type'), () => toggleWay('type'));
  const mic = choice('Microphone: I speak', inputHas(input, 'mic'), () => toggleWay('mic'));
  kb.disabled = mic.disabled = T.busy;
  pick.append(kb, mic);
  host.append(pick, el('p', 'tut-why', T.busy ? 'Saving…' : 'Either, or both.'));
  if (inputHas(input, 'type')) host.append(hotkey('TalkType'));
  if (!inputHas(input, 'mic')) return;
  host.append(hotkey('TalkMic'));
  if (needsStatus(host)) return;
  const r = Setup.K.micCheck && Setup.K.micCheck.result;
  // How long recognition took is what decides whether local speech is good enough on this PC.
  if (r && typeof r.transcript === 'string' && r.ok)
    host.append(el('div', 'tut-wait good', 'Heard "' + (r.transcript.trim() || '…') + '" in '
                                         + Math.round(r.ms || 0) + ' ms' + (r.model ? ' (' + r.model + ')' : '')));
  const card = Setup.micSection();
  if (card) host.append(card);
}

// The answer has its own guarded route; /api/set refuses telemetry.consent (docs/design/telemetry.md §3.3).
async function setConsent(share) {
  const m = await post('api/telemetry/consent', { share });
  if (m && m.ok) { if (T.cfg) T.cfg.consent = share ? 'yes' : 'no'; }
  else T.note = 'could not save the metrics answer: ' + ((m && m.error) || 'no answer');
  render();
}

function settingsPage(host) {
  if (needsCfg(host)) return;
  adultBlock(host);
  const c = T.cfg || {};
  const pick = el('div', 'tut-choices');
  pick.append(choice('Yes, share', c.consent === 'yes', () => setConsent(true)),
              choice('No', c.consent === 'no', () => setConsent(false)));
  host.append(block('Share anonymous metrics?', pick,
    el('p', 'tut-why', 'Anonymous, aggregate numbers from NightCityNet players who chose to share them: latency '
                     + 'and error rates of the AI, speech generation and speech recognition. No audio and no text '
                     + 'is ever sent or stored, and nothing that identifies you. Change it any time here.')));
  const vo = el('div', 'tut-choices');
  vo.append(choice('Yes, I have permission', c.vo_permission === 'yes', () => setVoPermission(true)),
            choice('No', c.vo_permission === 'no', () => setVoPermission(false)));
  host.append(block("Do you have permission to use the game's own voice lines?", vo,
    el('p', 'tut-why', "Yes sends a few short clips of each character's lines from the game to your voice "
                     + 'service, which makes that character a voice of their own, and V too. No gives everyone, '
                     + "V included, the voice service's stock voices, and nothing is cloned. Change it any time "
                     + 'here or on the Voices tab.')));
}

// Guarded like the metrics answer; /api/set refuses voices.vo_permission (docs/design/vo-permission.md §5).
async function setVoPermission(permitted) {
  const m = await post('api/voices/vo-permission', { permitted });
  if (m && m.ok) { if (T.cfg) T.cfg.vo_permission = permitted ? 'yes' : 'no'; noteVoPermission(permitted); }
  else T.note = 'could not save the voice permission answer: ' + ((m && m.error) || 'no answer');
  render();
}

function adultBlock(host) {
  const c = T.cfg || {};
  // "No" also switches adult content off, over an earlier yes.
  const age = el('div', 'tut-choices');
  age.append(
    choice('Yes', c.adult_ok === 'yes', async () => {
      if (await setCfg('tutorial.adult_ok', 'yes')) c.adult_ok = 'yes';
      render();
    }),
    choice('No', c.adult_ok === 'no', async () => {
      if (await setCfg('tutorial.adult_ok', 'no') && await setCfg('content.adult_content', false)) {
        c.adult_ok = 'no'; c.adult = false;
      }
      render();
    }));
  const ageBlock = block('Are you 18 or older?', age);
  if (c.adult_ok === 'yes') {
    const row = el('label', 'tut-check');
    const box = el('input');
    box.type = 'checkbox';
    box.checked = !!c.adult;
    box.onchange = async () => {
      if (await setCfg('content.adult_content', box.checked)) c.adult = box.checked;
      render();
    };
    row.append(box, el('span', null, 'Enable adult content'));
    ageBlock.append(row, el('p', 'tut-why', 'Sex scenes and undressing. Off keeps the game stream-safe. '
                                          + 'Switching it off does not end a scene already playing.'));
    if (c.adult) ageBlock.append(hotkey('IntimateAim'));
  }
  host.append(ageBlock);
}

// Left: the features as a list; right (renderMedia): the clip of the one picked.
function featuresPage(host) {
  const list = el('div', 'tut-features');
  for (const f of FEATURES) {
    const b = el('button', 'tut-feature' + (f.id === T.feature ? ' on' : ''));
    b.type = 'button';
    b.append(el('b', null, f.title), el('span', null, f.text));
    b.onclick = () => { T.feature = f.id; render(); };
    list.append(b);
  }
  host.append(list);
}

function tourPage(host) {
  const pick = el('div', 'tut-choices');
  const yes = el('button', 'tut-btn primary', 'YES, SHOW ME');
  yes.type = 'button';
  yes.onclick = () => finish(true);
  const no = el('button', 'tut-btn', 'NO THANKS');
  no.type = 'button';
  no.onclick = () => finish(false);
  pick.append(yes, no);
  host.append(pick, el('p', 'tut-why', 'The TOUR button in the left rail runs it again later.'));
}

const PAGES = {
  welcome: welcomePage,
  llm:     (h) => servicePage(h, Setup.llmSection),
  voice:   (h) => servicePage(h, Setup.voiceSection),
  talk:    talkPage,
  settings: settingsPage,
  features: featuresPage,
  tour:    tourPage,
};

// ---------------------------------------------------------------------------
// the frame
// ---------------------------------------------------------------------------

// The talk page varies by how you talk (a cloud microphone shows its key's sign-up), the voice page by
// the chosen voice service.
function mediaVariant(step) {
  if (step.id === 'talk') {
    const input = T.cfg && T.cfg.input;
    const stt = Setup.K.status && Setup.K.status.stt;
    return inputHas(input, 'mic') && stt && stt.backend === 'cloud' ? 'cloud' : input;
  }
  if (step.id === 'features') return T.feature;
  const tts = step.id === 'voice' && Setup.K.status && Setup.K.status.tts;
  const chosen = tts && Array.isArray(tts.providers) && tts.providers.find((p) => p.selected);
  return chosen ? chosen.backend : '';
}

function renderMedia(host, step) {
  const m = mediaFor(step.id, mediaVariant(step));
  // A repaint must not restart a clip already playing.
  const playing = host.firstElementChild;
  if (m.clip && playing && playing.tagName === 'VIDEO' && playing.dataset.clip === m.clip) return;
  host.textContent = '';
  if (m.clip) {
    const v = el('video', 'tut-media');
    v.dataset.clip = m.clip;
    v.src = 'tutorial/' + m.clip;
    v.autoplay = true; v.loop = true; v.muted = true; v.playsInline = true;
    host.append(v);
    return;
  }
  // The page repaints on every poll; the slide shown is kept per slot so a repaint does not rewind it.
  if (T.slides.slot !== m.slot) T.slides = { slot: m.slot, i: 0 };
  const n = m.slides.length;
  const i = Math.min(T.slides.i, n - 1);
  const s = m.slides[i];
  if (s.img) {
    // Screenshots of other sites sit blurred until asked for, so they do not look like the panel.
    const veiled = !T.shown.has(m.slot);
    const shot = el('div', 'tut-shot' + (veiled ? ' veiled' : ''));
    const img = el('img', 'tut-media');
    img.src = 'tutorial/' + s.img;
    img.alt = s.caption || step.title;
    shot.append(img);
    if (veiled) {
      const reveal = el('button', 'tut-btn tut-reveal', 'Click to show the tutorial');
      reveal.type = 'button';
      shot.onclick = () => { T.shown.add(m.slot); renderMedia(host, step); };
      shot.append(reveal);
    }
    host.append(shot);
  } else {
    // An empty slide says where its picture goes, so filling it needs no reading of this file.
    const ph = el('div', 'tut-placeholder');
    ph.append(el('b', null, n > 1 ? 'Picture for step ' + (i + 1) : 'Picture or clip for this page'),
              el('p', null, 'Put the file in web/tutorial/ and name it in web/tutorial/steps.js, MEDIA["' + m.slot + '"]'
                            + (n > 1 ? '.slides[' + i + '].img.' : '.')));
    host.append(ph);
  }
  if (s.caption) host.append(el('p', 'tut-caption', (n > 1 ? (i + 1) + '. ' : '') + s.caption));
  if (n < 2) return;
  const show = (j) => { T.slides.i = j; renderMedia(host, step); };
  const nav = el('div', 'tut-slide-nav');
  const prev = el('button', 'tut-btn', '‹');
  prev.type = 'button';
  prev.disabled = i === 0;
  prev.onclick = () => show(i - 1);
  const dots = el('div', 'tut-dots');
  for (let j = 0; j < n; j++) {
    const d = el('button', 'tut-dot' + (j === i ? ' on' : ''));
    d.type = 'button';
    d.title = 'Step ' + (j + 1);
    d.onclick = () => show(j);
    dots.append(d);
  }
  const next = el('button', 'tut-btn', '›');
  next.type = 'button';
  next.disabled = i === n - 1;
  next.onclick = () => show(i + 1);
  nav.append(prev, dots, el('span', 'tut-count', (i + 1) + ' / ' + n), next);
  host.append(nav);
}

// Setup.K.page: paints the current page into the overlay's left pane, and the frame around it.
function paintPage(left) {
  const t = { cfg: T.cfg };
  const k = Setup.K;
  const step = STEPS[T.step];

  const strip = $('tut-steps');
  strip.textContent = '';
  STEPS.forEach((s, i) => {
    const li = el('li', (i === T.step ? 'on ' : '') + (s.done(t, k) ? 'done' : ''),
                  String(i + 1).padStart(2, '0') + ' · ' + s.title);
    li.onclick = () => go(i);
    strip.append(li);
  });
  strip.hidden = false;
  $('tut-right').hidden = false;
  $('tut-foot').hidden = false;
  $('setup-card').classList.add('wizard');
  $('setup-lede').textContent = step.lede;

  left.append(el('h2', 'tut-title', step.title));
  if (T.cfgErr) left.append(el('p', 'tut-why bad', T.cfgErr));
  PAGES[step.id](left);
  if (T.note) left.append(el('p', 'tut-why bad', T.note));
  renderMedia($('tut-right'), step);

  const done = step.free || step.done(t, k);
  const last = T.step === STEPS.length - 1;
  $('tut-back').disabled = T.step === 0;
  const next = $('tut-next');
  next.textContent = T.step === 0 ? 'START' : last ? 'FINISH' : 'NEXT';
  next.disabled = !done;
  $('tut-hint').textContent = done ? '' : step.need;
  // A required page is skipped with a HOLD, like the gate's CLOSE (setup.js HOLD_MS): it is a decision.
  const skip = $('tut-skip');
  skip.hidden = T.step === 0 || last;
  skip.textContent = step.required ? 'HOLD TO SKIP' : 'SKIP THIS STEP';
}

async function go(i) {
  if (i < 0 || i >= STEPS.length) return;
  T.step = i;
  T.note = '';
  if (T.cfg && i > (T.cfg.step || 0) && await setCfg('tutorial.step', i)) T.cfg.step = i;
  render();
}

async function markDone() {
  if (T.cfg && T.cfg.done !== true && await setCfg('tutorial.done', true)) T.cfg.done = true;
}

async function finish(tour) {
  if (T.cfg && (T.cfg.step || 0) < TOUR_ANSWERED && await setCfg('tutorial.step', TOUR_ANSWERED)) T.cfg.step = TOUR_ANSWERED;
  await markDone();
  Setup.closeSetup();
  if (tour) startTour();
}

let holdTimer = null;
let held = false;   // a hold just skipped: the click its release fires must not skip the next page too
function wire() {
  $('tut-back').onclick = () => go(T.step - 1);
  $('tut-next').onclick = () => (T.step === STEPS.length - 1 ? finish(false) : go(T.step + 1));
  const skip = $('tut-skip');
  const startHold = () => {
    skip.classList.add('holding');
    holdTimer = setTimeout(() => { held = true; skip.classList.remove('holding'); go(T.step + 1); }, Setup.HOLD_MS);
  };
  const cancel = () => { clearTimeout(holdTimer); holdTimer = null; skip.classList.remove('holding'); };
  skip.onclick = () => {
    if (held) { held = false; return; }
    if (!STEPS[T.step].required) go(T.step + 1);
  };
  skip.onpointerdown = () => { held = false; if (STEPS[T.step].required) startHold(); };
  skip.onpointerup = cancel; skip.onpointerleave = cancel; skip.onpointercancel = cancel;
  // Enter / Space hold too, as on the gate's CLOSE (setup.js wireClose); preventDefault stops the
  // browser's own click on release.
  skip.onkeydown = (e) => {
    if (e.key !== 'Enter' && e.key !== ' ' && e.key !== 'Spacebar') return;
    e.preventDefault();
    if (e.repeat) return;
    held = false;
    if (STEPS[T.step].required) startHold(); else go(T.step + 1);
  };
  skip.onkeyup = (e) => {
    if (e.key === 'Enter' || e.key === ' ' || e.key === 'Spacebar') { e.preventDefault(); cancel(); }
  };
}

// ---------------------------------------------------------------------------
// lifecycle: app.js installs it at boot and calls opened / closed around the overlay
// ---------------------------------------------------------------------------

// At boot: installs the wizard into the overlay and answers whether this install has never finished
// it, in which case app.js opens the overlay whatever the keys say.
export async function install() {
  Setup.mount();
  wire();
  Setup.K.page = paintPage;
  T.sysP = loadSystem();
  await loadCfg();
  const first = !!(T.cfg && T.cfg.done === false);
  T.step = !first ? 1
    : typeof T.cfg.step === 'number' ? Math.min(Math.max(T.cfg.step, 0), STEPS.length - 1) : 0;
  return first;
}

// The SETUP button: a finished install goes straight to the settings, past the welcome.
export function opened() {
  T.note = '';
  if (T.cfg && T.cfg.done === true) T.step = 1;
  if (!T.cfg) loadCfg().then(render);
}

// Leaving the overlay by CLOSE or the gate's hold counts as finished: SETUP brings it back.
export function closed() { markDone(); }
