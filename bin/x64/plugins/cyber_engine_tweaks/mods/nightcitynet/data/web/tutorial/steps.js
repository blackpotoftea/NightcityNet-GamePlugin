// steps.js — the setup wizard's pages, as data: what each one needs before NEXT, and the rules that
// decide it. Pure, no DOM, so web/tests/test_tutorial.mjs runs it as is.
// docs/design/first-run-tutorial.md §2.
'use strict';

// `done` reads the live state, never a stored "step done" flag (§2.3): a deleted key un-does its page.
// It ticks the step strip and unlocks NEXT; a `free` page has no setting, so NEXT is always open and
// it ticks only once passed.
//   t  the wizard's own state: { cfg: {done, step, adult_ok, input, adult, consent, vo_permission} }
//   k  setup.js's K: { status, results, micCheck }
export const STEPS = [
  { id: 'welcome', title: 'Welcome',
    lede: 'NightCityNet lets you talk to anyone in Night City, and they talk back. A few steps get it '
        + 'working: the AI that thinks for them, the voice they speak with, and how you talk to them.',
    need: '',
    free: true,
    done: (t) => !!(t.cfg && (t.cfg.done === true || t.cfg.step >= 1)) },
  { id: 'llm', title: 'Language model',
    lede: 'The model is what NPCs think and talk with. Paste your key, then press TEST: an answer back means it works.',
    need: 'Press TEST and get an answer back.',
    required: true,
    done: (t, k) => llmDone(k) },
  { id: 'voice', title: 'Voice',
    lede: 'Who speaks the lines out loud. Pick a voice service, or "none" to read subtitles instead.',
    need: 'Pick a service and press TEST, or pick none.',
    done: (t, k) => voiceDone(k) },
  { id: 'talk', title: 'How you talk',
    lede: 'Type to NPCs, speak to them with your microphone, or both.',
    need: 'Pick at least one. For the microphone, run the check: START, speak, STOP.',
    done: (t, k) => talkDone(t, k) },
  { id: 'settings', title: 'Settings',
    lede: "Three questions: what the mod may show, whether to share anonymous metrics, and whether "
        + "you have permission to use the game's own voice lines.",
    need: 'Answer all three questions.',
    done: (t) => !!(t.cfg && t.cfg.adult_ok && t.cfg.consent && t.cfg.vo_permission) },
  { id: 'features', title: 'Main features',
    lede: 'What you can do in the game. Pick one to see it.',
    need: '',
    free: true,
    // Nothing to set here, so it never ticks.
    done: () => false },
  { id: 'tour',title: 'Tour',
    lede: 'The mod is set up. Want a quick tour of what the panel can do?',
    need: '',
    free: true,
    // Answered on this page only: finishing writes `step` past the last page (TOUR_ANSWERED). Closing
    // the overlay sets `done` but is no answer.
    done: (t) => !!(t.cfg && t.cfg.step >= TOUR_ANSWERED) },
];

export function llmDone(k) {
  const keys = k && k.status && Array.isArray(k.status.keys) ? k.status.keys : [];
  const key = keys.find((x) => x.provider === 'llm');
  if (!key) return false;
  const r = k.results && k.results[key.id];
  return !!(r && r.ok) || !key.required;
}

export function voiceDone(k) {
  const tts = k && k.status && k.status.tts;
  const list = tts && Array.isArray(tts.providers) ? tts.providers : [];
  const chosen = list.find((p) => p.selected);
  if (!chosen) return false;
  if (chosen.backend === 'none') return true;
  const id = chosen.needsKey === false ? 'provider:' + chosen.backend : chosen.keyField;
  const r = k.results && k.results[id];
  return !!(r && r.ok);
}

// A microphone that is on and has heard words.
export function micDone(k) {
  const stt = k && k.status && k.status.stt;
  if (!stt || stt.backend === 'none') return false;
  const r = k.micCheck && k.micCheck.result;
  return !!(r && r.ok && typeof r.transcript === 'string' && r.transcript.trim());
}

// The tour page's YES / NO / FINISH writes tutorial.step = this, one past the last page.
export const TOUR_ANSWERED = 7;

// The features page's list; each has its own media slot, `features-<id>`.
export const FEATURES = [
  { id: 'talk',      title: 'Talk to NPCs',     text: 'Face anyone and press your talk key. Type or speak; they answer out loud, and remember it.' },
  { id: 'phone',     title: 'Phone and texts',  text: 'Your contacts answer texts and calls themselves, and some text or call you first.' },
  { id: 'inventory', title: 'Inventory',        text: 'NPCs carry their own things and money. Buy, sell, give and ask for items by talking.' },
  { id: 'people',    title: 'Crowd and cast',   text: 'Story characters are always the same person. A stranger is new after a load, unless you keep them.' },
  { id: 'party',     title: 'Party',            text: 'Ask someone to come with you, hire them, tell them to wait. They come back when you load the save.' },
  { id: 'gear',      title: 'Party inventory',  text: "Open a companion's inventory to arm them, hand them items and take them back." },
];

// tutorial.input is "", "type", "mic" or "both": the two ways to talk are independent toggles.
export function inputHas(input, way) { return input === way || input === 'both'; }

export function inputWith(input, way, on) {
  const type = way === 'type' ? on : inputHas(input, 'type');
  const mic  = way === 'mic'  ? on : inputHas(input, 'mic');
  return type && mic ? 'both' : type ? 'type' : mic ? 'mic' : '';
}

export function talkDone(t, k) {
  const input = t && t.cfg && t.cfg.input;
  if (inputHas(input, 'mic')) return micDone(k);
  return inputHas(input, 'type');
}

// The talk keys, as init.lua registers them. `adult` shows only with adult content on.
export const HOTKEYS = [
  { id: 'TalkType',    label: 'Talk to NPC (Type / press again to Send)', what: 'Opens the box to type to whoever you face; press again to send.', input: 'type' },
  { id: 'TalkMic',     label: 'Talk to NPC (hold to speak)', what: 'Hold, speak, release.', input: 'mic' },
  { id: 'IntimateAim', label: 'Make a move on the NPC in your crosshair', what: 'Adult content.', adult: true },
];

// What the right panel shows: a `clip`, or `slides` stepped through with arrows. Files go in
// web/tutorial/; a slide with no `img` shows its caption and where the file goes. `clip` wins.
// `<id>-<variant>` beats `<id>`: the talk page's variant is tutorial.input (`cloud` for a cloud mic), the voice page's the
// chosen voice service, the features page's the feature picked.
const slide = (caption, img = '') => ({ img, caption });
export const MEDIA = {
  'welcome':       { clip: '', slides: [] },
  'llm':           { clip: '', slides: [
    slide('Go to openrouter.ai and click Get API Key to sign up, or log in.', 'openrouter_step01_signup.png'),
    slide('Open API Keys and click New Key.', 'openrouter_step02_api_keys_new_key.png'),
    slide('Name the key, pick an expiration and a credit limit, click Create. Copy the key and paste it here.',
          'openrouter_step03_create_key.png'),
    slide('Open Credits and click Add Credits. The default AI is paid: without credit nobody answers.',
          'openrouter_step04_credits_add.png'),
    slide('Pick a payment method, enter an amount, click Purchase. Then press TEST here.',
          'openrouter_step05_purchase_credits.png'),
  ] },
  'voice':         { clip: '', slides: [] },
  'voice-inworld': { clip: '', slides: [
    slide('Go to inworld.ai and click Get Started to sign up, or Log in.', 'inworld_step01_signup.png'),
    slide('Open API Keys and click Generate new key.', 'inworld_step02_api_keys_generate.png'),
    slide('Name the key, set Voices to Write, click Generate. Copy the Base64 credentials exactly and paste them here.',
          'inworld_step03_new_key_form.png'),
    slide('Open Billing and click Add Credits.', 'inworld_step04_billing_add_credits.png'),
    slide('Pick an amount and click Buy credits. Then press TEST here.', 'inworld_step05_buy_credits.png'),
  ] },
  'talk':          { clip: '', slides: [] },
  'talk-type':     { clip: '', slides: [] },
  'talk-mic':      { clip: '', slides: [] },
  'talk-both':     { clip: '', slides: [] },
  'talk-cloud':    { clip: '', slides: [
    slide('Go to openai.com, click Log in, then API Platform. New here? Sign up.',
          'openai_whisper_step01_login_api_platform.png'),
    slide('Open API keys and click Create new secret key.', 'openai_whisper_step02_api_keys_create.png'),
    slide('Name it, pick an expiration, click Create secret key. Copy the key (it starts with sk-) and paste it here.',
          'openai_whisper_step03_secret_key_form.png'),
    slide('Open Settings, then Billing, and click Buy credits.', 'openai_whisper_step04_billing_buy_credits.png'),
    slide('Enter an amount ($5 or more), pick or add a card, click Continue. Then run the check here: START, speak, STOP.',
          'openai_whisper_step05_add_credit_balance.png'),
  ] },
  'settings':      { clip: '', slides: [] },
  'features':      { clip: '', slides: [] },
  'features-talk':      { clip: '', slides: [] },
  'features-phone':     { clip: '', slides: [] },
  'features-inventory': { clip: '', slides: [] },
  'features-people':    { clip: '', slides: [] },
  'features-party':     { clip: '', slides: [] },
  'features-gear':      { clip: '', slides: [] },
  'tour':          { clip: '', slides: [] },
};

// Always at least one slide, so an empty slot still shows its placeholder.
export function mediaFor(stepId, variant) {
  const own = variant && MEDIA[stepId + '-' + variant];
  const m = own || MEDIA[stepId] || { clip: '', slides: [] };
  return { slot: own ? stepId + '-' + variant : stepId, clip: m.clip || '',
           slides: m.slides && m.slides.length ? m.slides : [slide('')] };
}

// The panel tour, offered on the last page and from the rail's TOUR button (§3). Each `element` must
// exist in index.html; test_tutorial.mjs holds that.
export const TOUR = [
  { element: '.tab[data-tab="status"]',   title: 'Status',   text: 'Is the mod running, and what just happened in the game.' },
  { element: '.tab[data-tab="npcs"]',     title: 'NPCs',     text: 'Everybody the mod knows: who they are, what they remember, how they sound.' },
  { element: '.tab[data-tab="map"]',      title: 'Map',      text: 'Where everyone is, live.' },
  { element: '.tab[data-tab="voices"]',   title: 'Voices',   text: 'Hear and change any voice.' },
  { element: '.tab[data-tab="settings"]', title: 'Settings', text: 'Every setting the mod has. The ones you need were in the setup.' },
  { element: '#open-keys',                title: 'Setup',    text: 'Your keys, voice and microphone again, whenever you want them.' },
  { element: '.rail-link',                title: 'Wiki',     text: 'How to play with the mod, and what to do when something goes wrong.' },
];
