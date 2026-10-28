// voices.js — who has a cloned voice, who only has a sample, and what the shared account holds.
//
// THE TAB EXISTS TO ANSWER ONE QUESTION: why does this character sound like a stranger. Every row
// carries its `state`, and each state is a different fix -- `sample-only` means clone it, `unmapped`
// means there is no sample to clone from, `static`/`dynamic` mean the voice is there and the problem
// is elsewhere. The list is deliberately not filtered down to "voices we have": a cast member with
// no voice is the thing you came here to find.
//
// TWO LISTS, AND THE DIFFERENCE MATTERS. Static is the curated cast and nothing evicts it. Dynamic
// is a bounded pool where the least-recently-used clone is deleted to make room. Promote/demote move
// a key between them, which is the whole point of the distinction being visible.
//
// DESTRUCTIVE ACTIONS ARM, THEY DO NOT CONFIRM. No window.confirm: a modal blocks the page, and this
// panel is also driven by automation. A delete button becomes "sure?" for four seconds instead --
// same protection, no blocking dialog. The DLL's guards are the real safety net (web/VoiceApi.h);
// this only stops a mis-click.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';
import { parseRoute, routeHash } from '../core/route.js';
import { canCloneVoices } from '../core/store.js';
import { beginVoicePane, leaveVoicePane, renderGameLines } from './vo-lines.js';
import { paintVoPermission } from './vo-permission.js';

// V has no NPC sheet, so the NPC pane's game-line picker is offered here for V's two voice keys.
const PLAYER_KEYS = new Set(['v_female', 'v_male']);

export const MARKUP = `
    <div class="card side voice-list">
      <div class="card-head">
        <span>VOICES</span><span class="right" id="voice-count">0</span>
      </div>
      <input id="voice-filter" type="search" placeholder="filter voices…" autocomplete="off">
      <div class="voice-pools" id="voice-pools"></div>
      <div class="near" id="voice-rows"></div>
      <div class="voice-foot" id="voice-foot"></div>
    </div>
    <div class="voice-right">
      <div class="card vo-permission" id="voice-vo-permission" hidden></div>
      <div class="card voice-slots" id="voice-slots">
        <div class="card-head">
          <span id="voice-slots-title">SLOTS</span>
          <button class="vbtn warn right" id="voice-slots-clear" type="button"
                  title="Deletes every clone of ours on the account and releases whoever spoke with one, so their next line re-clones (voices.auto). Inworld's own voices and the Skyrim project's stay.">clear all</button>
          <button class="vbtn" id="voice-slots-read" type="button">read account</button>
        </div>
        <div class="vslots">
          <div class="vslot-row" id="voice-slots-stats"></div>
          <div class="vcap-row" id="voice-slots-caps"></div>
        </div>
      </div>
      <div class="card grow voice-detail" id="voice-detail">
        <div class="card-head">
          <span id="voice-title">SELECT A VOICE</span>
          <span class="vstatus" id="voice-status"></span>
          <button class="vbtn right" id="voice-stats" type="button">api cost</button>
          <button class="vbtn right" id="voice-account" type="button" hidden>account</button>
          <span class="right vstate" id="voice-state"></span>
        </div>
        <div class="voice-body" id="voice-body">
          <p class="empty">Every key the runtime can resolve a voice for, plus every extracted sample
            that could become one. A row that says <b>sample-only</b> has audio on disk and no clone;
            a row that says <b>unmapped</b> has neither.</p>
        </div>
      </div>
    </div>`;

export function wire() {
  $('voice-filter').oninput = (e) => { V.filter = e.target.value; renderVoiceList(); };
  $('voice-account').onclick = () => loadRemote();
  // QUIET: this button is about the numbers on the card above, not about replacing whatever the
  // detail pane is showing. Same request either way -- see loadRemote.
  $('voice-slots-read').onclick = () => loadRemote({ quiet: true });
  arm($('voice-slots-clear'), 'clear-all', () =>
    act('clear all', () => postJSON('api/voices/clear', {}).then((r) => {
      if (!r.ok) return r;
      const note = r.deleted.length + ' deleted · ' + (r.unmapped + r.unfrozen) + ' released · ' +
                   r.kept.length + ' left alone';
      // A PART THAT FAILED is a failure, not a smaller "ok": whatever it was still points at the account.
      const failed = r.failed || [];
      return failed.length ? { ok: false, error: note + ' · ' + failed.length + ' failed: ' + failed[0].what +
                                                 ' (' + failed[0].error + ')' }
                           : { ...r, note };
    })));
  $('voice-stats').onclick = () => loadStats();
  renderPools();
  renderSlots();
  loadCaps();
}

// ---------------------------------------------------------------------------

export const V = {
  data: null,        // the last /api/voices payload
  filter: '',
  pool: '',          // '' | static | dynamic | unmapped | sample
  selected: null,
  remote: null,      // the account listing, only once it has been asked for
  busy: false,       // one network action at a time; the DLL's worker pool is small
  armed: null,       // id of the destructive button currently showing "sure?"
  // WHAT THE LAST ACTION DID, held as STATE rather than written straight to the DOM. An action ends
  // by reloading the list, which repaints the detail pane, which used to wipe the status line the
  // action had just written -- so a clone that worked looked like a click that did nothing. Whoever
  // paints last now reads the same variable, and there is no ordering left to get wrong.
  status: null,      // {text, cls}
  line: '',          // the preview sentence; '' means "use the default for this character"
  caps: null,        // {dynamic, account} as CONFIGURED -- see the slots card below
  remoteBusy: false, // an account read is in flight; `remote` still holds the PREVIOUS answer
  service: null,     // who answered last time; null = not asked yet, so the first load is not a switch
};

function paintStatus() {
  const el = $('voice-status');
  if (!el) return;
  el.textContent = V.status ? V.status.text : '';
  el.className   = 'vstatus' + (V.status && V.status.cls ? ' ' + V.status.cls : '');
}

// What a voice says when you press preview and have not typed anything. Names the character, so the
// clip tells you WHO you are listening to as well as how they sound.
function defaultLine(key) {
  return 'Hi, my name is ' + key + '. This is what I sound like in Night City.';
}

// IS THIS VOICE ONE OF OURS? THE SERVER ANSWERS -- only the provider knows its own id scheme. The
// row carries `ours`; the prefix test is the fallback for a DLL from before it, and matches what
// that DLL would have refused.
function isOurClone(voiceId, row) {
  if (row && typeof row.ours === 'boolean') return row.ours;
  const v = voiceId || '';
  return v.startsWith('default-') || v.includes('__');
}

const POOLS = [
  ['',         'all'],
  ['static',   'cast'],
  ['dynamic',  'pool'],     // a promoted body too: its voice, held in the save, is one the pool gave
  ['unmapped', 'no voice'],
];

function renderPools() {
  const host = $('voice-pools');
  host.textContent = '';
  for (const [id, label] of POOLS) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'vpool' + (V.pool === id ? ' on' : '');
    b.textContent = label;
    b.onclick = () => { V.pool = id; loadVoices(); };
    host.append(b);
  }
}

// THE SERVICE CAN CHANGE WITH THIS TAB ALREADY OPEN -- the setup screen is a modal over it, and
// nothing re-runs the loader when the dropdown behind it writes a different backend. `setTab` only
// fires on entering a tab you are already standing in.
//
// HERE, NOT IN app.js's POLLER, because a decision in app.js is a decision no test can reach: it has
// module-level timers and listeners and cannot be imported. This is the one that shipped broken
// twice, so it lives where test_voice_slots.mjs can drive it. Returns true when it reloaded.
let seenProvider = null;

export function noteStatus(status) {
  const who = (status && status.host && status.host.voiceProvider) || '';
  const first = seenProvider === null;
  const changed = !first && who !== seenProvider;
  seenProvider = who;
  // NOT ON THE FIRST READING: the tab's own open already loaded it, and reloading here would spend a
  // second request on every panel launch.
  if (changed) loadVoices();
  return changed;
}

export async function loadVoices() {
  const q = new URLSearchParams({ q: V.filter, pool: V.pool });
  // An empty voice list and a failed fetch must not look identical.
  try {
    V.data = await getJSON('api/voices?' + q.toString());
  } catch (e) {
    const host = $('voice-rows');
    if (host) {
      host.textContent = '';
      const t = document.createElement('div');
      t.className = 'txt';
      t.textContent = 'Could not read the voices: ' + String((e && e.message) || e);
      host.append(t);
    }
    return;
  }
  // A DIFFERENT SERVICE ANSWERS DIFFERENTLY. `remote` is one account's listing, and kept across a
  // switch it is another's -- or, coming back from a local model, the refusal that model earned,
  // which the fetch below then declines to replace because it is no longer null.
  const svcNow = V.data?.service || '';
  if (V.service !== null && V.service !== svcNow) { V.remote = null; V.caps = null; }
  V.service = svcNow;

  renderPools();
  renderVoiceList();
  renderAccountVisibility();
  paintVoPermission();
  // Once per open, not per tab click: a real round trip, and every action below refreshes it after
  // the fact. Not awaited, so the list paints now. Skipped entirely with no account to read.
  if (V.remote === null && hasAccount()) loadRemote({ quiet: true });
  // AWAITED. openVoice clears the status line as its first act, and it is async -- fire-and-forget
  // meant its continuation landed AFTER act() had written "clone ok", wiping the only feedback the
  // click ever produced. The clone worked; the panel just looked like it had done nothing.
  if (V.selected) await openVoice(V.selected);
}

// Not `service` being set -- a local model names itself there and still has no account. Defaults
// true so an older DLL's payload keeps the panels it was written for.
export function hasAccount() { return V.data ? V.data.account !== false : true; }

// Hidden, not drawn empty: zeroed slots read as a broken account rather than as no account.
function renderAccountVisibility() {
  const acct = hasAccount();
  const svc  = V.data?.service || '';
  const card = $('voice-slots');
  if (card) card.hidden = !acct;
  const title = $('voice-slots-title');
  if (title) title.textContent = (svc ? svc + ' slots' : 'slots').toUpperCase();
  const browse = $('voice-account');
  if (browse) browse.hidden = !acct;
}

// ---------------------------------------------------------------------------
// the slots card — AN ACCOUNT'S SCARCITY, and that is not a placeholder
//
// Every number here is an account model: one shared pool, a plan ceiling the API does not report, a
// second project spending against it. A local backend has none of that, which is why the card is
// hidden there rather than zeroed. A backend with different scarcity REPLACES this card.
//
// TWO CEILINGS, AND THEY ARE NOT THE SAME NUMBER:
//   account_cap  what we BELIEVE the whole plan holds. A belief, not a reading — Inworld returns no
//                quota field, so `free` is only ever this minus the clones the listing came back
//                with. Set it above the plan and it reports headroom that does not exist, and the
//                clone then fails mid-turn on an NPC who is waiting to speak.
//   dynamic_cap  how many of those slots WE may hold as on-demand clones. Reaching it evicts the
//                least-recently-used one. This is the number somebody actually comes here to change.
const CAP_DYNAMIC = 'voices.dynamic_cap';
const CAP_ACCOUNT = 'voices.account_cap';

// What a saved value still has to wait for. The panel says which, because "saved" and "in effect"
// are different moments and a config write that needs a restart looks identical to one that does not.
const APPLIES = { reload: 'the DLL re-reads it', restart: 'needs a restart', lua: 'Lua re-reads it' };

// The CONFIGURED caps, read from the same file the inputs write to. Not from the counts payload:
// that carries the LIVE ceiling the registry is running on, and the two disagree for exactly as long
// as a write is waiting to be picked up -- which is a state worth showing, not one worth hiding.
async function loadCaps() {
  let r;
  try { r = await getJSON('api/config'); }
  catch (e) { V.caps = { error: String((e && e.message) || e) }; renderSlots(); return; }
  const sec = (r.sections || []).find((s) => s.id === 'voices');
  const val = (id) => {
    const f = ((sec && sec.fields) || []).find((x) => x.id === id);
    // NOT `|| 0`: a key the config does not carry and a ceiling of zero are different answers, and
    // zero would draw as a real limit somebody set.
    return f && f.value !== undefined ? f.value : null;
  };
  V.caps = { dynamic: val(CAP_DYNAMIC), account: val(CAP_ACCOUNT) };
  renderSlots();
}

function slotStat(host, label, value, cls, help) {
  const s = document.createElement('span');
  s.className = 'vslot' + (cls ? ' ' + cls : '');
  if (help) s.title = help;
  const b = document.createElement('b');
  b.textContent = (value === null || value === undefined) ? '—' : String(value);
  const t = document.createElement('i');
  t.textContent = label;
  s.append(b, t);
  host.append(s);
}

function capField(host, label, id, value, help) {
  const wrap = document.createElement('label');
  wrap.className = 'vcap';
  wrap.title = help;
  const t = document.createElement('span'); t.textContent = label;
  const inp = document.createElement('input');
  inp.type = 'number'; inp.min = '0'; inp.step = '1';
  inp.value = (value === null || value === undefined) ? '' : String(value);
  const st = document.createElement('em'); st.className = 'vcap-st';
  // ON CHANGE, NOT ON INPUT. Every keystroke in a number field is a value -- typing "100" over "10"
  // would POST 1, then 10, then 100, and the two throwaway writes are real config rewrites.
  inp.onchange = () => commitCap(id, inp, st);
  wrap.append(t, inp, st);
  host.append(wrap);
}

async function commitCap(id, inp, st) {
  const n = Number(inp.value);
  if (inp.value === '' || !Number.isFinite(n) || n < 0) {
    st.textContent = 'a whole number, 0 or more';
    st.className = 'vcap-st bad';
    return;
  }
  st.textContent = 'saving…';
  st.className = 'vcap-st';
  const m = await postJSON('api/set', { id, value: Math.round(n) });
  if (!m || !m.ok) {
    st.textContent = (m && m.error) || 'refused';
    st.className = 'vcap-st bad';
    return;
  }
  // THE ACK IS AUTHORITATIVE. The server coerces (2.7 -> 2), and showing what you typed instead of
  // what was stored is how a panel starts lying -- the Settings tab holds the same rule.
  inp.value = String(m.value);
  if (V.caps) V.caps[id === CAP_DYNAMIC ? 'dynamic' : 'account'] = m.value;
  st.textContent = 'saved — ' + (APPLIES[m.applies] || m.applies || 'unknown when it applies');
  st.className = 'vcap-st ok';
  // The account row is arithmetic on account_cap, so it is wrong the moment that changes. Repaint
  // the stats WITHOUT rebuilding the inputs -- that would blow away the line just written.
  renderSlotStats();
}

// The stats half only. Split from renderSlots so a save can refresh the numbers without destroying
// the input the reader is still looking at.
function renderSlotStats() {
  const host = $('voice-slots-stats');
  if (!host) return;
  host.textContent = '';

  const local = (V.data && V.data.counts) || {};
  const acct  = (V.remote && V.remote.ok && V.remote.counts) || null;
  // THE CAP THE ARITHMETIC BELOW USES. A freshly saved account_cap has not reached the DLL yet, so
  // recomputing `free` from the live payload would show the old headroom under the new ceiling.
  const cap   = (V.caps && typeof V.caps.account === 'number') ? V.caps.account
              : (acct ? acct.cap : null);
  const inUse = acct ? acct.custom : null;
  const free  = (acct && typeof cap === 'number') ? Math.max(0, cap - acct.custom) : null;

  // ACCOUNT: unknown until somebody spends the call. NOT zero -- an unread account and an empty one
  // are different answers, and this one is shared with the Skyrim project.
  // `typeof cap`, never a truthiness test: a cap of 0 is a real setting (no slots at all) and `&&`
  // would read it as "no cap configured" -- the exact rule world-predicates.md holds for booleans.
  slotStat(host, 'in use', inUse,
           (inUse !== null && typeof cap === 'number' && inUse >= cap) ? 'bad' : '',
           'clones on the account. Stock voices are Inworld\'s and cost no slot.');
  slotStat(host, 'free', free, free === 0 ? 'bad' : (free !== null && free < 10 ? 'warn' : ''),
           'account cap minus the clones actually on it — an ESTIMATE, since Inworld reports no quota.');
  slotStat(host, 'ours', acct ? acct.mine : null, '', 'clones tagged to this project.');
  slotStat(host, 'skyrim', acct ? acct.skyrim : null, '',
           'the other project\'s clones. The account is SHARED; these spend the same quota.');

  // OURS: no second call needed -- but our clones are READ OFF THE ACCOUNT at startup, so until that
  // listing lands an empty pool is "not read yet", not "none", and a failed one says why.
  const live = typeof local.dynamicCap === 'number' ? local.dynamicCap : null;
  const listing = (V.data && V.data.listing) || {};
  const unread = listing.state === 'pending' || listing.state === 'failed';
  const pool = unread ? null : (local.dynamic ?? null);
  slotStat(host, 'in our pool', pool === null ? null : pool + '/' + (live === null ? '—' : live),
           (pool !== null && live !== null && pool >= live) ? 'warn' : '',
           'on-demand clones we hold. At the ceiling, the next one evicts the least-recently-used.');
  if (unread) {
    const t = document.createElement('span');
    t.className = 'vslot-note' + (listing.state === 'failed' ? ' warn' : '');
    t.textContent = listing.state === 'pending'
      ? 'our clones: the game is still reading the account…'
      : 'our clones could not be read off the account: ' + (listing.error || 'no reason given') +
        ' — the cast is cloned or adopted one by one meanwhile.';
    host.append(t);
  }

  if (!acct) {
    const t = document.createElement('span');
    t.className = 'vslot-note';
    // THREE STATES, NOT TWO. "in flight" told as "press the button" is the same lie this card exists
    // to avoid -- and it is the state the reader sees for the first ~640 ms of every panel load,
    // since the read now starts on its own.
    t.textContent = V.remoteBusy   ? 'reading the account…'
                  : (V.remote && !V.remote.ok)
                                   ? 'account: ' + (V.remote.error || 'could not be read')
                                   : 'the account has not been read — press “read account”, which ' +
                                     'spends a real Inworld call.';
    host.append(t);
  }
  // A WRITE THAT HAS NOT LANDED YET, said out loud. Without this the input reads 20, the ratio reads
  // /10, and nothing on the card explains why they disagree.
  if (V.caps && typeof V.caps.dynamic === 'number' && typeof live === 'number' &&
      V.caps.dynamic !== live) {
    const t = document.createElement('span');
    t.className = 'vslot-note warn';
    t.textContent = 'the pool ceiling is saved as ' + V.caps.dynamic + ' and the runtime is still on ' +
                    live + ' — it changes when the DLL re-reads the config.';
    host.append(t);
  }
}

export function renderSlots() {
  const caps = $('voice-slots-caps');
  if (!caps) return;
  caps.textContent = '';
  if (V.caps && V.caps.error) {
    const t = document.createElement('span');
    t.className = 'vslot-note warn';
    t.textContent = 'the caps could not be read: ' + V.caps.error;
    caps.append(t);
  } else {
    capField(caps, 'our pool ceiling', CAP_DYNAMIC, V.caps ? V.caps.dynamic : null,
             'voices.dynamic_cap — how many on-demand clones WE may hold. Reaching it evicts the ' +
             'least-recently-used one. This does not change what the account allows.');
    capField(caps, 'account cap', CAP_ACCOUNT, V.caps ? V.caps.account : null,
             'voices.account_cap — what we believe the whole Inworld plan holds. A belief, not a ' +
             'reading. Set it above the plan and the panel reports headroom that does not exist.');
  }
  renderSlotStats();
}

function badge(state) {
  const b = document.createElement('span');
  b.className = 'vbadge ' + state;
  b.textContent = state === 'static'      ? 'CAST'
                : state === 'dynamic'     ? 'POOL'
                : state === 'sample-only' ? 'WAV'
                : '—';
  return b;
}

// ONE WAY TO PUT A KEY ON THE PANE, for a row click and for a link (#voices/<key>): a different
// person starts with no status and no preview line left over from the last one.
export function select(key) {
  if (V.selected !== key) { V.status = null; V.line = ''; }
  V.selected = key;
}

// THE ADDRESS FOLLOWS THE PANE, so a reload reopens who is on screen rather than who was linked to.
// replaceState: no hashchange to re-route on, and no history entry per click.
function keepAddress(key) {
  if (typeof history === 'undefined' || typeof location === 'undefined') return;
  if (parseRoute(location.hash).tab === 'voices') history.replaceState(null, '', routeHash('voices', key));
}

export function renderVoiceList() {
  if (!V.data) return;
  // The server already applied `pool`; the text filter is applied here too so typing does not need
  // a round trip per keystroke.
  const q = V.filter.trim().toLowerCase();
  const rows = V.data.voices.filter((r) => !q ||
    (r.key || '').toLowerCase().includes(q) ||
    (r.name || '').toLowerCase().includes(q) ||
    (r.displayName || '').toLowerCase().includes(q));

  const c = V.data.counts || {};
  $('voice-count').textContent = rows.length;
  const foot = $('voice-foot');
  foot.textContent = '';
  const add = (label, value, cls) => {
    const s = document.createElement('span');
    if (cls) s.className = cls;
    const b = document.createElement('b'); b.textContent = value;
    s.append(b, document.createTextNode(' ' + label));
    foot.append(s);
  };
  // NOT ZERO BEFORE THE ACCOUNT IS READ: the cast and the pool are read off it, so an unread count is '…'.
  const ls = (V.data.listing && V.data.listing.state) || '';
  const known = ls !== 'pending' && ls !== 'failed';
  add('cast', known ? (c.static ?? 0) : '…');
  // The pool is the one with a ceiling, so it is shown AS a ratio -- "8 pool" does not tell you the
  // next clone is about to evict somebody and "8/10" does.
  add('pool', (known ? (c.dynamic ?? 0) : '…') + '/' + (c.dynamicCap ?? 0),
      known && (c.dynamic ?? 0) >= (c.dynamicCap ?? 0) ? 'warn' : '');
  add('no voice', c.sampleOnly ?? 0);
  // The card above reads the SAME counts payload, so it refreshes with the list rather than lagging
  // a fetch behind it.
  renderSlotStats();

  const host = $('voice-rows');
  host.textContent = '';
  for (const r of rows) {
    const row = document.createElement('div');
    row.className = 'voice-row' + (V.selected === r.key ? ' on' : '');
    const nm = document.createElement('span');
    nm.className = 'nm';
    // THE PERSON FIRST. A promoted body's voice is filed under its npcId (`anon_10002718`), which is
    // not a name -- so the row read as a stray key beside Panam and Judy. The key still shows, small,
    // because it is what every button on this pane acts on.
    nm.textContent = r.name || r.key;
    row.append(nm);
    if (r.name) {
      const sub = document.createElement('span');
      sub.className = 'dim';
      sub.textContent = r.key;
      row.append(sub);
    }
    row.append(badge(r.state));
    // Selecting a DIFFERENT character clears the last action's result; re-selecting the same one
    // (which is what a reload does) keeps it, so the outcome survives its own refresh.
    row.onclick = () => {
      select(r.key);
      keepAddress(r.key);
      openVoice(r.key);
    };
    host.append(row);
  }
  if (!rows.length) {
    const p = document.createElement('p');
    p.className = 'empty';
    p.textContent = V.data.voices.length ? 'nothing matches that filter'
      : 'no voices and no samples. Point voices.samples_dir at a folder of <voiceTag>.wav files.';
    host.append(p);
  }
}

// ---------------------------------------------------------------------------
// the detail pane
// ---------------------------------------------------------------------------

function rowFor(key) {
  return (V.data?.voices || []).find((r) => r.key === key) || null;
}

function say(msg, cls) {
  const el = document.createElement('div');
  el.className = 'vnote' + (cls ? ' ' + cls : '');
  el.textContent = msg;
  return el;
}

// One in-flight action at a time. Each of these parks an httplib worker for as long as Inworld takes
// (a clone is seconds), and the server has four; firing three at once starves the pool and the whole
// panel looks dead.
// `opts.account: false` says this action cannot move a number on the slots card. DEFAULT IS TRUE on
// purpose: an action added later that DOES touch Inworld goes stale-proof without anyone remembering
// to opt in, and the one exception (preview, which synthesises audio and changes no listing) is
// cheap to name. Everything else does move it -- a clone or a delete obviously, but attach, move and
// unmap too, because the class the account listing reports is derived from the voice's TAGS.
async function act(label, fn, opts) {
  if (V.busy) return { ok: false, error: 'busy' };
  V.busy = true;
  V.status = { text: label + '…', cls: 'busy' };
  paintStatus();

  const t0 = performance.now();
  let r;
  try { r = await fn(); }
  catch (e) { r = { ok: false, error: 'no answer from the DLL' }; }
  V.busy = false;

  // How long it took, always. A clone is seconds of somebody else's server and the only way to know
  // whether "slow" is normal is to have watched the normal one.
  const ms = Math.round(performance.now() - t0);
  // A RE-CLONE THAT KEPT THE OLD VOICE SAYS WHY: it is still on the shared account, and a quiet "ok"
  // leaves somebody wondering where the slot went.
  const kept = r.ok && r.replaced && r.replaced.kept ? ' · the old voice stays: ' + r.replaced.kept : '';
  const note = r.ok && r.note ? ' · ' + r.note : '';
  V.status = r.ok ? { text: label + ' ok · ' + ms + ' ms' + kept + note, cls: 'ok' }
                  : { text: (r.error || 'failed') + ' · ' + ms + ' ms', cls: 'err' };
  await loadVoices();          // repaints, and paintStatus reads V.status -- order no longer matters
  // AFTER, NOT INSTEAD. The slots card reads the account listing, which the action above may have
  // just changed; without this a delete freed a slot and the card went on reporting the old number
  // until somebody pressed a button. Runs even when the action FAILED -- a clone that reports failure
  // after the service already created the voice is exactly when a stale count is most misleading.
  // Only where there IS an account: otherwise every action spent a round trip on an endpoint that can
  // only refuse, and left `remote` parked in a failed state.
  if (!(opts && opts.account === false) && hasAccount()) await loadRemote({ quiet: true });
  return r;
}

// A destructive button arms on the first click and fires on the second, disarming itself after four
// seconds. See the header: no window.confirm.
//
// ONLY ONE BUTTON MAY LOOK ARMED, and it must be the one that IS. Arming a second button used to
// leave the first stuck showing a red "sure?" while `V.armed` had moved on -- so the scariest-looking
// control on the pane was the one that would not fire, and clicking it merely re-armed it. A button
// that misreports its own state is worse than no arming at all on a control that destroys a clone.
let disarmCurrent = null;

// A DOUBLE-CLICK IS ONE DECISION: its second click lands before anybody has read "sure?", and on a
// delete that is a clone gone from a shared account.
const ARM_SETTLE_MS = 400;

function arm(btn, id, run) {
  const label = btn.textContent;
  let armedAt = 0;
  const disarm = () => {
    V.armed = null;
    disarmCurrent = null;
    btn.textContent = label;
    btn.classList.remove('armed');
  };
  btn.onclick = () => {
    if (V.armed === id) {
      if (Date.now() - armedAt < ARM_SETTLE_MS) return;
      disarm(); run(); return;
    }
    if (disarmCurrent) disarmCurrent();      // whatever was armed before is now visibly not
    V.armed = id;
    disarmCurrent = disarm;
    armedAt = Date.now();
    btn.textContent = 'sure?';
    btn.classList.add('armed');
    setTimeout(() => { if (V.armed === id) disarm(); }, 4000);
  };
}

// The account listing, fetched at most once per session. It is ~550 ms and 300 rows, so it is not
// loaded with the page and not re-fetched per character -- but once it is here, every subsequent
// attach is instant.
async function ensureRemote() {
  if (V.remote && V.remote.ok) return V.remote;
  V.remote = await getJSON('api/voices/remote').catch(() => ({ ok: false, error: 'no answer' }));
  return V.remote;
}

// Grouped, because the three groups mean different things: ours is what this project cloned, stock
// is Inworld's own library (free, unlimited, costs no slot), and the third is the other project's --
// usable, but worth knowing you are borrowing it.
const ATTACH_GROUPS = [
  ['yours',          (v) => v.class === 'in-use' || v.class === 'cyberpunk' || v.class === 'orphan'],
  ['Inworld stock',  (v) => v.class === 'stock'],
  ['other projects', (v) => v.class === 'skyrim'],
];

// `current` = the voice this person speaks with now ('' = none), so the pick REPLACES it -- and the
// box opens ON it, marked, rather than on whichever voice sorts first and reads as theirs. `inSave` =
// that voice is held in their save row rather than filed under the key. The request is the same.
function attachBlock(key, current, inSave) {
  const changing = !!current;
  const wrap = document.createElement('div');
  wrap.className = 'vattach';
  const h = document.createElement('h3');
  h.textContent = changing ? 'change their voice' : 'attach an existing voice';
  const hint = document.createElement('p');
  hint.className = 'vhint';
  hint.textContent = changing
    ? (inSave ? 'Held in this save, beside their face' : 'Filed under ' + key) +
      ' — hear one before you give it to them.'
    : 'Already on the account — no sample needed and nothing is uploaded.';
  wrap.append(h, hint);
  // IN WORDS, before the account is read: the list below costs a round trip.
  if (changing) {
    const cur = document.createElement('p');
    cur.className = 'vhint vcurrent';
    cur.textContent = 'current: ' + current;
    wrap.append(cur);
  }

  const load = document.createElement('button');
  load.type = 'button';
  load.className = 'vbtn';
  load.textContent = 'browse the account';

  const paint = (remote) => {
    load.remove();
    if (!remote.ok) { wrap.append(say(remote.error || 'could not read the account', 'warn')); return; }

    const row = document.createElement('div');
    row.className = 'vactions';
    const sel = document.createElement('select');
    sel.className = 'vpick';
    const mark = (v) => (v.displayName || v.voiceId) + (current && v.voiceId === current ? ' (current)' : '');
    // A CURRENT VOICE THE LISTING DOES NOT HOLD is still theirs, and still what the box must show.
    if (current && !remote.voices.some((v) => v.voiceId === current)) {
      const g = document.createElement('optgroup');
      g.label = 'current';
      const o = document.createElement('option');
      o.value = current;
      o.textContent = mark({ voiceId: current });
      g.append(o);
      sel.append(g);
    }
    for (const [label, match] of ATTACH_GROUPS) {
      const rows = remote.voices.filter(match);
      if (!rows.length) continue;
      const g = document.createElement('optgroup');
      g.label = label + ' (' + rows.length + ')';
      for (const v of rows.sort((a, b) => (a.displayName || '').localeCompare(b.displayName || ''))) {
        const o = document.createElement('option');
        o.value = v.voiceId;
        o.textContent = mark(v);
        g.append(o);
      }
      sel.append(g);
    }
    if (current) sel.value = current;
    // HEAR IT BEFORE YOU GIVE IT TO THEM. Attaching is cheap to undo, but a voice you have not heard
    // is a guess -- and for a kept NPC this is the only way to audition one, since the row has no
    // voice yet for the preview button below to play. Previews the SELECTION, not the row.
    const hear = document.createElement('button');
    hear.type = 'button';
    hear.className = 'vbtn';
    hear.textContent = '▶ hear';
    hear.onclick = () => act('preview', async () => {
      const text = (V.line || '').trim() || defaultLine(key);
      const r = await postJSON('api/voices/preview', { voiceId: sel.value, text });
      if (r.ok) new Audio('data:' + r.mime + ';base64,' + r.audioB64).play().catch(() => {});
      return r;
      // Synthesis only: it creates no voice and changes no mapping, so it must not cost an account
      // re-read afterwards.
    }, { account: false });

    const go = document.createElement('button');
    go.type = 'button';
    go.className = 'vbtn go';
    go.textContent = changing ? 'change' : 'attach';
    go.onclick = () => act('attach', () => fetch('api/voice', {
      method: 'PATCH', headers: { 'Content-Type': 'application/json' },
      // NO POOL: an attached voice is a person's choice, written to voice_choices.json, and nothing
      // ages a person's choice out -- the server files it static whatever is sent.
      body: JSON.stringify({ key, voiceId: sel.value }),
    }).then((r) => r.json()));
    // NOTHING TO CHANGE while their own voice is the pick.
    const sync = () => { go.disabled = !!current && sel.value === current; };
    sel.onchange = sync;
    sync();
    row.append(sel, hear, go);
    wrap.append(row);
  };

  load.onclick = async () => {
    load.textContent = 'reading the account…';
    load.disabled = true;
    paint(await ensureRemote());
  };
  // Cached from an earlier open: skip the button entirely rather than making you press it again.
  if (V.remote && V.remote.ok) paint(V.remote); else wrap.append(load);
  return wrap;
}

// THE PICKED FILE IS SENT AS IT IS whenever the server can take it: a conversion only ever loses.
// The server's body cap (WebServer.cpp set_payload_max_length), less room for the rest of the JSON.
const UPLOAD_BODY_MAX = (2 << 20) - 1024;
const UPLOAD_SECONDS = 14;      // the provider's cut; the server trims a WAV there itself, an MP3 it cannot
const UPLOAD_MAX_RATE = 48000;  // a converted WAV above this does not fit the body cap at 14 s
const UPLOAD_MIN_RATE = 8000;   // the lowest every browser's OfflineAudioContext accepts

// MPEG Layer III bitrates in kbps by index, MPEG-1 then MPEG-2/2.5; 0 (free) and 15 (bad) are not frames.
const MP3_KBPS = [[0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320],
                  [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]];

// A Layer III frame header at p, as {ver, rate, len}, or null. FLAC (FF F8) and ADTS AAC (FF F1)
// carry the same sync and layer 00, which is why the layer is checked.
function mp3Frame(bytes, p) {
  if (p + 4 > bytes.length || bytes[p] !== 0xff || (bytes[p + 1] & 0xe0) !== 0xe0) return null;
  const ver = (bytes[p + 1] >> 3) & 3, layer = (bytes[p + 1] >> 1) & 3;
  const br = bytes[p + 2] >> 4, idx = (bytes[p + 2] >> 2) & 3, pad = (bytes[p + 2] >> 1) & 1;
  if (ver === 1 || layer !== 1 || br === 0 || br === 15 || idx === 3) return null;
  const base = [44100, 48000, 32000][idx];
  const rate = ver === 3 ? base : ver === 2 ? base / 2 : base / 4;
  const kbps = MP3_KBPS[ver === 3 ? 0 : 1][br];
  return { ver, rate, len: Math.floor((ver === 3 ? 144 : 72) * kbps * 1000 / rate) + pad };
}

// What the bytes are and their own sample rate, from the header -- decodeAudioData resamples to the
// context's rate and does not say what it started from.
export function sniffAudio(bytes) {
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const str = (at, n) => String.fromCharCode(...bytes.subarray(at, at + n));
  if (bytes.length >= 12 && str(0, 4) === 'RIFF' && str(8, 4) === 'WAVE') {
    for (let p = 12; p + 8 <= bytes.length; p += 8 + dv.getUint32(p + 4, true) + (dv.getUint32(p + 4, true) & 1)) {
      if (str(p, 4) === 'fmt ' && p + 16 <= bytes.length)
        return { kind: 'wav', pcm: dv.getUint16(p + 8, true) === 1, rate: dv.getUint32(p + 12, true) };
    }
    return { kind: 'wav', pcm: false, rate: 0 };
  }
  let p = 0;
  if (bytes.length >= 10 && str(0, 3) === 'ID3')
    p = 10 + ((bytes[6] & 0x7f) << 21 | (bytes[7] & 0x7f) << 14 | (bytes[8] & 0x7f) << 7 | (bytes[9] & 0x7f));
  // Bounded past the tag, not from the start: an ID3 tag with cover art runs to hundreds of KB.
  // A frame counts only when the NEXT one sits where its length says: 64 KB of OGG or M4A holds a
  // lone sync-shaped byte pair almost surely, and two in step almost never.
  for (const end = Math.min(bytes.length - 3, p + (1 << 16)); p < end; ++p) {
    const f = mp3Frame(bytes, p);
    if (!f) continue;
    const next = mp3Frame(bytes, p + f.len);
    if (next ? next.ver === f.ver && next.rate === f.rate : p + f.len === bytes.length)
      return { kind: 'mp3', rate: f.rate };
  }
  return { kind: '', rate: 0 };
}

export function encodeWav(samples, rate) {
  const n = samples.length;
  const dv = new DataView(new ArrayBuffer(44 + n * 2));
  const tag = (at, s) => { for (let i = 0; i < 4; ++i) dv.setUint8(at + i, s.charCodeAt(i)); };
  tag(0, 'RIFF'); dv.setUint32(4, 36 + n * 2, true); tag(8, 'WAVE');
  tag(12, 'fmt '); dv.setUint32(16, 16, true); dv.setUint16(20, 1, true); dv.setUint16(22, 1, true);
  dv.setUint32(24, rate, true); dv.setUint32(28, rate * 2, true); dv.setUint16(32, 2, true); dv.setUint16(34, 16, true);
  tag(36, 'data'); dv.setUint32(40, n * 2, true);
  for (let i = 0; i < n; ++i) {
    const s = Math.max(-1, Math.min(1, samples[i]));
    dv.setInt16(44 + i * 2, s < 0 ? s * 0x8000 : s * 0x7fff, true);
  }
  return new Uint8Array(dv.buffer);
}

function toBase64(bytes) {
  let bin = '';
  // Chunked: one apply() over 600k arguments overflows the stack.
  for (let i = 0; i < bytes.length; i += 0x8000)
    bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}

// The original when it fits and the service can read it whole: a PCM WAV anywhere (the server trims
// it losslessly), an MP3 only on Inworld and only inside its cut. Otherwise a mono WAV of the first
// 14 s at the file's own rate -- ElevenLabs labels every sample WAV, and the local server reads only WAV.
async function uploadSample(file, service) {
  const bytes = new Uint8Array(await file.arrayBuffer());
  const src = sniffAudio(bytes);
  const fits = Math.ceil(bytes.length / 3) * 4 <= UPLOAD_BODY_MAX;
  const asPicked = () => ({ audioB64: toBase64(bytes), note: 'sent as picked (' + src.kind + ')' });
  // BEFORE ANY DECODE: the browser need not be able to play a WAV the server reads.
  if (fits && src.kind === 'wav' && src.pcm) return asPicked();

  const rate = Math.max(UPLOAD_MIN_RATE, Math.min(src.rate || UPLOAD_MAX_RATE, UPLOAD_MAX_RATE));
  // A copy: decodeAudioData detaches the buffer it is handed.
  const decoded = await new OfflineAudioContext(1, 1, rate).decodeAudioData(bytes.slice().buffer);
  if (fits && src.kind === 'mp3' && service === 'inworld' && decoded.duration <= UPLOAD_SECONDS) return asPicked();

  const len = Math.min(Math.ceil(decoded.duration * rate), rate * UPLOAD_SECONDS);
  if (len < 1) throw new Error('it holds no audio');
  const ctx = new OfflineAudioContext(1, len, rate);
  const node = ctx.createBufferSource();
  node.buffer = decoded;
  node.connect(ctx.destination);
  node.start();
  const out = await ctx.startRendering();
  return { audioB64: toBase64(encodeWav(out.getChannelData(0), rate)),
           note: 'converted to ' + rate + ' Hz mono WAV' + (len < decoded.duration * rate ? ', first 14 s' : '') };
}

export async function openVoice(key) {
  V.selected = key;
  leaveVoicePane();
  renderVoiceList();

  let p;
  try {
    p = await getJSON('api/voice?key=' + encodeURIComponent(key));
  } catch (e) {
    // Otherwise the row highlights and the pane keeps the PREVIOUS voice on screen under it.
    if (V.selected !== key) return;
    $('voice-title').textContent = key;
    const st = $('voice-state');
    if (st) { st.textContent = 'unreadable'; st.className = 'right vstate'; }
    say('could not read ' + key + ': ' + String((e && e.message) || e), true);
    return;
  }

  $('voice-title').textContent = key;
  const st = $('voice-state');
  st.textContent = p.state || '';
  st.className = 'right vstate ' + (p.state || '');
  paintStatus();

  const body = $('voice-body');
  body.textContent = '';

  const meta = document.createElement('div');
  meta.className = 'meta';
  // A promoted body has no registry pool, and reads as the pool's like its state says.
  const bits = [['pool', p.pool || (p.state === 'dynamic' ? 'dynamic' : '—')],
                // WHERE THE ROW CAME FROM, which is what the buttons below can do to it.
                ['from', p.origin === 'choice' ? 'attached by hand'
                       : p.origin === 'listing' ? 'our clone, on the account' : '—'],
                // THE VOICE THEY SPEAK WITH: the list's if there is one, else the one held in the save.
                ['voice', p.voiceId || (p.frozen ? p.frozen + ' (held in the save)' : 'none')],
                // WHO, then what the voice is called on the account -- two different names, and the
                // one that answers "whose row is this" goes first.
                ['who', p.name || '—'],
                ['name', p.displayName || '—'],
                ['sample', p.sample ? p.sample.file : 'none'],
                ['seconds', p.sample?.seconds ?? '—'],
                ['used by', (p.usedBy || []).join(', ') || 'nobody']];
  for (const [k, v] of bits) {
    const s = document.createElement('span');
    const b = document.createElement('b'); b.textContent = k + ' ';
    s.append(b, document.createTextNode(String(v)));
    meta.append(s);
  }
  body.append(meta);

  if (Array.isArray(p.tags) && p.tags.length) {
    const chips = document.createElement('div');
    chips.className = 'chips';
    for (const t of p.tags) {
      const c = document.createElement('span'); c.className = 'chip'; c.textContent = t;
      chips.append(c);
    }
    body.append(chips);
  }

  // A profile that hard-codes a voice id WINS when the registry has nothing, so a key that looks
  // unmapped here can still speak. Worth saying out loud; it has confused this before.
  if (p.pinnedIn) body.append(say('data/characters/' + p.pinnedIn +
    ' pins this voice id in its own profile — that wins if the registry has no mapping.', 'warn'));

  const bar = document.createElement('div');
  bar.className = 'vactions';
  const button = (label, cls, fn) => {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'vbtn' + (cls ? ' ' + cls : '');
    b.textContent = label;
    if (fn) b.onclick = fn;
    bar.append(b);
    return b;
  };

  // TWO QUESTIONS, NOT ONE. `canClone` covers a local build, which has no account to be "ready";
  // `writable` stays account-shaped, because deleting a clone off one is what it gates.
  const canClone = V.data?.canClone !== undefined
    ? !!V.data.canClone
    : !!(V.data?.remoteWrites && V.data?.remoteReady);   // older DLL: the old rule
  const writable = V.data?.remoteWrites && V.data?.remoteReady;

  // THE LINE, editable. A fixed sample sentence tells you the voice works; a line you chose tells
  // you whether it works for the thing you are about to make this character say. It also lets a
  // clone be judged on the sounds it is actually bad at -- sibilants, a name, a laugh.
  // SHOWN WITHOUT A VOICE TOO. A row with no mapping is exactly the one you audition candidates for
  // -- a kept NPC, or a cast member with a sample and no clone -- and the line is what you audition
  // them WITH. Gating it on p.voiceId meant the box appeared only once the choice was already made.
  let lineBox = null;
  {
    const wrap = document.createElement('div');
    wrap.className = 'vline';
    const h = document.createElement('h3');
    h.textContent = 'preview line';
    lineBox = document.createElement('input');
    lineBox.type = 'text';
    lineBox.id = 'voice-line';
    lineBox.placeholder = defaultLine(key);
    lineBox.value = V.line;
    lineBox.autocomplete = 'off';
    // Kept in V so the repaint after a preview does not throw away what you typed.
    lineBox.oninput = () => { V.line = lineBox.value; };
    lineBox.onkeydown = (e) => { if (e.key === 'Enter') doPreview(); };
    wrap.append(h, lineBox);
    body.append(wrap);
  }

  const doPreview = () => act('preview', async () => {
    // Empty box => the placeholder is what plays. The placeholder IS the default, so what you hear
    // is what the field showed you.
    const text = (V.line || '').trim() || defaultLine(key);
    const r = await postJSON('api/voices/preview', { key, text });
    if (r.ok) new Audio('data:' + r.mime + ';base64,' + r.audioB64).play().catch(() => {});
    return r;
    // SYNTHESIS, NOT A LISTING CHANGE. The only action here that creates no voice and re-tags none,
    // so it is the only one that must not spend a second Inworld round trip confirming that.
  }, { account: false });

  // A mapped voice, or -- with no account to audition from -- anything the server can be asked for.
  if (p.voiceId || (!hasAccount() && V.data?.canPreview)) button('▶ preview', 'go', doPreview);

  // ATTACH SOMETHING THAT ALREADY EXISTS. The account is the record of what has been cloned, so a
  // key with no voice does not need a sample on this machine to get one -- it needs a pick from a
  // list the service already has. This is the path that keeps `voices.samples_dir` optional: nothing
  // is uploaded, nothing is copied, and it works with the stock library too.
  // ...and a KEPT body can change their mind afterwards. For everyone else a voice already set is
  // changed by unmapping first (a cast row's mapping is a deliberate thing to undo); for somebody V
  // kept the pick is theirs to revise, and it writes their save row rather than the cast map.
  // ...where there is a list to pick from; with no account the browse button reads nothing.
  if (hasAccount() && (!p.voiceId || p.kept))
    body.append(attachBlock(key, p.voiceId || p.frozen || '', !p.voiceId && !!p.frozen));

  // A clone button with no cloner behind it is a POST that 501s, so it is absent rather than
  // failing. Attaching a voice the service already has is not cloning, and stays.
  if (p.hasSample && canClone && canCloneVoices()) {
    if (!p.voiceId) {
      button('clone → pool', 'go', () =>
        act('clone', () => postJSON('api/voices', { key, pool: 'dynamic' })));
      button('clone → cast', 'go', () =>
        act('clone', () => postJSON('api/voices', { key, pool: 'static' })));
    } else {
      // Re-clone REPLACES: the old voice goes only after the new one is mapped, and only if the
      // account tags it ours and nothing else speaks with it (voice::RetireReplaced).
      arm(button('re-clone', 'warn'), 'reclone-' + key, () =>
        act('re-clone', () => postJSON('api/voices', { key, pool: p.pool || 'dynamic', replace: true })));
    }
  }

  // A SAMPLE OF YOUR OWN, cloned onto this key: it needs no samples_dir, and a mapping wins over the
  // default voice. A first one goes to the cast -- a voice somebody picked is not the LRU's to evict.
  if (canClone && canCloneVoices()) {
    const file = document.createElement('input');
    file.type = 'file';
    file.accept = 'audio/*';
    file.hidden = true;
    file.className = 'vupload-file';
    file.onchange = () => {
      const f = file.files && file.files[0];
      file.value = '';   // or picking the same file again fires no change
      if (!f) return;
      // act() drops a second action silently; a pick that went nowhere has to say so.
      if (V.busy) {
        V.status = { text: f.name + ' not sent: another action is still running — pick it again after', cls: 'err' };
        paintStatus();
        return;
      }
      act('upload', async () => {
        let up;
        try { up = await uploadSample(f, V.data?.service); }
        catch (e) { return { ok: false, error: 'could not decode ' + f.name + ': ' + String((e && e.message) || e) }; }
        const r = await postJSON('api/voices', { key, audioB64: up.audioB64, pool: p.pool || 'static',
                                                 replace: !!p.voiceId });
        return r.ok ? { ...r, note: [r.note, up.note].filter(Boolean).join(' · ') } : r;
      });
    };
    bar.append(file);
    if (!p.voiceId) button('upload sample → cast', 'go', () => file.click());
    // Replaces like re-clone: the old voice goes only once the new one is mapped.
    else arm(button('replace with upload', 'warn'), 'upload-' + key, () => file.click());
  }

  if (p.voiceId) {
    // A MOVE IS A RETAG of our clone on the account; a voice attached by hand has no pool to move.
    if (p.origin !== 'choice') {
      const to = p.pool === 'static' ? 'dynamic' : 'static';
      button(p.pool === 'static' ? 'demote → pool' : 'promote → cast', '', () =>
        act('move', () => fetch('api/voice', {
          method: 'PATCH', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ key, pool: to }),
        }).then((r) => r.json())));
    }

    // UNMAP is not DELETE. This one takes the voice off the character and leaves the clone alone;
    // two separate buttons because they are two separate decisions with different costs. For our
    // clone it lasts THE SESSION: the clone is still on the account, and the next start files it again.
    const unmap = button('unmap', 'warn');
    if (p.origin === 'listing') unmap.title = 'lasts until the game restarts; delete the clone to make it for good';
    arm(unmap, 'unmap-' + key, () =>
      act('unmap', () => fetch('api/voice', {
        method: 'DELETE', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ key }),
      }).then((r) => r.json())
        .then((r) => (r.ok && r.until === 'restart'
          ? { ...r, note: 'until the game restarts — the clone is still on the account' } : r))));

    // NOT OURS TO DELETE. One of Inworld's own voices costs no slot, is shared by every character
    // pointed at it, and the server refuses the request anyway (VoiceApi's guard 1) -- so the button
    // is disabled rather than offered and then refused. Unmap is still right: that takes the voice
    // off this character and touches nothing on the account.
    if (writable && !isOurClone(p.voiceId, p)) {
      const b = button('delete clone', 'danger');
      b.disabled = true;
      b.title = 'one of the service\'s own voices, not a clone of ours - nothing to delete. Use unmap.';
    } else if (writable) {
      arm(button('delete clone', 'danger'), 'del-' + key, () =>
        act('delete', async () => {
          const r = await fetch('api/voice', {
            method: 'DELETE', headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ key, remote: true }),
          }).then((x) => x.json());
          // A guard refusal comes back ok:true with the mapping removed. Reporting that as success
          // would hide the fact that the clone is still on the account.
          if (r.ok && r.remote && !r.remote.deleted && r.remote.refused)
            return { ok: false, error: 'refused: ' + r.remote.refused };
          return r;
        }));
    }
  }

  body.append(bar);

  // NO SERVICE AND NO KEY NEED DIFFERENT FIXES, and the server names which one it is -- including
  // which provider's key field -- so this pane never guesses a service from remoteReady.
  //
  // ...but a LOCAL MODEL is neither: it has no account by design, and the provider refusal would
  // read as a misconfiguration. It gets its own sentence, and only when there is genuinely no key.
  if (!hasAccount() && V.data?.canPreview)
    body.append(say((V.data.service || 'the speech server') + ' speaks these voices directly, so ' +
                    'there is no account, no slots and nothing to browse. A voice here is a ' +
                    'reference recording; preview plays it through the server itself.'));
  else if (V.data?.remoteRefused)
    body.append(say(V.data.remoteRefused, 'warn'));
  else if (!V.data?.remoteReady)
    body.append(say('The voice account cannot be reached, so nothing can be cloned or previewed.', 'warn'));
  else if (V.data?.voPermitted === false)
    body.append(say('No permission to use the game\'s voice lines (the question above): nothing is cloned, ' +
                    'and every character speaks in a stock voice.'));
  else if (!canCloneVoices())
    body.append(say('The voice service in use cannot clone voices, so there is nothing to clone with. ' +
                    'Attaching a voice it already has still works.'));
  else if (!V.data?.remoteWrites)
    body.append(say('voices.remote_writes is false: this is a read-only browser.', 'warn'));
  // Not a warning: no samples is the DEFAULT and everything above still works. Say what it costs
  // (making a NEW clone) and how to enable it, without implying something is broken.
  else if (!V.data?.samplesDir && !p.voiceId)
    body.append(say('Making a NEW clone needs a sample: upload one of your own, or point ' +
                    'voices.samples_dir at an absolute path where your extracted wavs already live — ' +
                    'nothing is copied into the mod. Attaching a voice the account already has needs no sample.'));

  if (PLAYER_KEYS.has(key)) {
    const host = document.createElement('div');
    host.className = 'npc-body vo-embed';
    const note = document.createElement('div');
    note.className = 'vo-note';
    host.append(note);
    body.append(host);
    const gen = beginVoicePane(note);
    await renderGameLines(host, { gen, idKey: key, candidates: [key], row: p, key,
                                  repaint: () => openVoice(key), scroller: body });
  }
}

// ---------------------------------------------------------------------------
// what the API costs
// ---------------------------------------------------------------------------

const ms = (v) => (v == null || v < 0) ? '—' : (v >= 1000 ? (v / 1000).toFixed(1) + ' s' : v + ' ms');
const kb = (v) => !v ? '—' : (v >= 1048576 ? (v / 1048576).toFixed(1) + ' MB'
                            : v >= 1024    ? Math.round(v / 1024) + ' KB' : v + ' B');

const usd = (v) => !v ? '—' : '$' + (v >= 1 ? v.toFixed(2) : v.toFixed(4));

// WHAT THE LLM CALLS COST, by call kind, as the provider billed them. "priced" against "calls" says how
// much of it is known: a provider that sends no cost still counts its calls.
function spendBlock(s) {
  if (!s || !Array.isArray(s.kinds) || !s.kinds.length) return [];
  const table = document.createElement('div');
  table.className = 'vstats';
  const head = document.createElement('div');
  head.className = 'vstats-row head';
  for (const h of ['LLM call', 'calls', 'priced', 'cost', 'per call']) {
    const c = document.createElement('span'); c.textContent = h; head.append(c);
  }
  table.append(head);
  for (const k of s.kinds) {
    const row = document.createElement('div');
    row.className = 'vstats-row';
    for (const text of [k.kind, String(k.calls), String(k.priced), usd(k.cost),
                        k.priced ? usd(k.cost / k.priced) : '—']) {
      const c = document.createElement('span'); c.textContent = text; row.append(c);
    }
    table.append(row);
  }
  const unpriced = s.calls - s.priced;
  return [say('LLM spend this session: ' + usd(s.total) + ' over ' + s.calls + ' call(s)' +
              (unpriced ? ', ' + unpriced + ' of them with no cost sent by the provider' : '') + '.'),
          table];
}

// Reads DLL memory, so it is cheap and can simply be re-fetched. Deliberately not polled: watching a
// counter tick is not the question, "what did that cost" is.
export async function loadStats() {
  const body = $('voice-body');
  $('voice-title').textContent = 'UPSTREAM API COST';
  $('voice-state').textContent = '';
  body.textContent = '';

  let r;
  try { r = await getJSON('api/upstream'); }
  catch (e) { r = { ok: false, error: 'no answer' }; }
  if (!r.ok) { body.append(say(r.error || 'could not read the stats', 'warn')); return; }

  const t = r.totals || {};
  const meta = document.createElement('div');
  meta.className = 'meta';
  for (const [k, v] of [['calls', t.calls], ['failed', t.failed], ['retries', t.retries],
                        ['time', ms(t.ms)], ['uploaded', kb(t.bytes?.sent)],
                        ['downloaded', kb(t.bytes?.received)]]) {
    const s = document.createElement('span');
    const b = document.createElement('b'); b.textContent = k + ' ';
    s.append(b, document.createTextNode(String(v ?? '—')));
    meta.append(s);
  }
  body.append(meta);
  body.append(...spendBlock(r.spend));

  if (!r.ops.length) {
    body.append(say('No upstream calls yet this session. The LLM and speech synthesis are both ' +
                    'counted, so this fills up on its own the first time an NPC answers.'));
    return;
  }

  const table = document.createElement('div');
  table.className = 'vstats';
  const head = document.createElement('div');
  head.className = 'vstats-row head';
  // TTFB has a column of its own rather than replacing p50, because it exists for streams and not
  // for anything else: an empty cell there means "this op has no such thing", not "it was instant".
  for (const h of ['provider · op', 'calls', 'fail', 'ttfb', 'p50', 'p95', 'max', 'sent', 'recv'])
    { const c = document.createElement('span'); c.textContent = h; head.append(c); }
  table.append(head);

  for (const o of r.ops) {
    const row = document.createElement('div');
    row.className = 'vstats-row' + (o.failed ? ' bad' : '');
    const cell = (text, cls) => {
      const c = document.createElement('span');
      if (cls) c.className = cls;
      c.textContent = text;
      return c;
    };
    const name = document.createElement('span');
    name.className = 'op';
    const prov = document.createElement('b');
    prov.className = 'prov';
    prov.textContent = o.provider + ' ';
    name.append(prov, document.createTextNode(o.op));
    row.append(name, cell(o.calls),
               cell(o.failed ? String(o.failed) : '—', o.failed ? 'err' : ''),
               cell(o.ttfb ? ms(o.ttfb.p50) : '—', o.ttfb ? 'ttfb' : ''),
               cell(ms(o.ms.p50)), cell(ms(o.ms.p95)), cell(ms(o.ms.max)),
               cell(kb(o.bytes.sent)), cell(kb(o.bytes.received)));
    // The percentile window, said out loud: p95 of 8 samples is not p95 of 256, and a table that
    // does not distinguish them invites reading noise as a measurement.
    row.title = o.provider + ' · ' + o.op + '\nwindow: last ' + o.window + ' call(s)' +
                (o.ttfb ? '\nfirst byte p50/p95: ' + ms(o.ttfb.p50) + ' / ' + ms(o.ttfb.p95) : '') +
                (o.retries ? '\nretries: ' + o.retries : '') +
                (o.lastError ? '\nlast error: ' + o.lastError : '');
    table.append(row);
  }
  body.append(table);

  // The LLM's total time is dominated by how much it chose to say; TTFB is the part the player feels
  // as a pause. Called out because it is the one row where the two differ by a lot.
  const stream = r.ops.find((o) => o.ttfb);
  if (stream)
    body.append(say(stream.provider + ' ' + stream.op + ': first byte at ' + ms(stream.ttfb.p50) +
                    ' (p50), whole response ' + ms(stream.ms.p50) + '. The first number is the ' +
                    'silence the player hears; the second is mostly how long the answer was.'));

  // Both ops exist only while timing is off for some lines; Inworld times every line (§13.1).
  const plain = r.ops.find((o) => o.op === 'tts.synthesize');
  const timed = r.ops.find((o) => o.op === 'tts.synthesize+timestamps');
  if (plain && timed && plain.ms.p50 >= 0 && timed.ms.p50 >= 0)
    body.append(say('Phoneme timestamps cost ' + ms(timed.ms.p50 - plain.ms.p50) +
                    ' at the median here (' + ms(plain.ms.p50) + ' → ' + ms(timed.ms.p50) + ').'));

  body.append(say('Counted since the DLL loaded, in memory only — a mod reload zeroes it. ' +
                  'Percentiles are over each op\'s recent window, not all time.'));

  const bar = document.createElement('div');
  bar.className = 'vactions';
  const reset = document.createElement('button');
  reset.type = 'button';
  reset.className = 'vbtn warn';
  reset.textContent = 'reset counters';
  reset.onclick = async () => { await postJSON('api/upstream/reset', {}); loadStats(); };
  bar.append(reset);
  body.append(bar);
}

// ---------------------------------------------------------------------------
// the account
// ---------------------------------------------------------------------------

// It pages the whole account (~550 voices) over the network. loadVoices STARTS it on first open and
// deliberately does not await it: browsing our own two lists must not wait on that or fail with it,
// which is the same reason it used to be a button and nothing else.
// ONE REQUEST, TWO CALLERS. `quiet` is the slots card asking for the numbers only -- it must not
// replace whatever the detail pane is showing, because the reader pressed a button on a different
// card. The listing itself is identical and costs the same real Inworld call either way.
export async function loadRemote(opts) {
  const quiet = !!(opts && opts.quiet);
  const body = $('voice-body');
  if (!quiet) {
    body.textContent = '';
    body.append(say('reading the account…'));
  }
  // The card draws three account states and this is what tells the first two apart. Set BEFORE the
  // await and cleared after, so a repaint landing mid-flight says "reading", not "press the button".
  V.remoteBusy = true;
  renderSlotStats();
  let r;
  try { r = await getJSON('api/voices/remote'); }
  catch (e) { r = { ok: false, error: 'no answer' }; }
  V.remoteBusy = false;
  V.remote = r;
  // THE CARD UPDATES EITHER WAY. The numbers on it are about the account, and the account has just
  // been read -- which button paid for it is not the card's business.
  renderSlotStats();
  if (quiet) return;

  // WHOSE ACCOUNT, from the payload: two services ship and the heading is not a constant any more.
  // A build with no provider sends service: "" -- "ACCOUNT" on its own names nothing, so say so.
  const svc = V.data?.service;
  $('voice-title').textContent = svc ? (svc + ' account').toUpperCase() : 'VOICE ACCOUNT';
  $('voice-state').textContent = '';
  body.textContent = '';
  if (!r.ok) { body.append(say(r.error || 'could not read the account', 'warn')); return; }

  const c = r.counts || {};
  const meta = document.createElement('div');
  meta.className = 'meta';
  // `custom` is the number that matters: the service's stock library comes back on the same call and
  // costs no slot, and counting it is how a cap looks breached when it is not.
  // A MISSING COUNT STILL SHOWS, as '—': an absent number and a zero are different answers. `plan` is
  // the exception — only a service that reports its tier has one, so it is omitted rather than dashed.
  const cells = [['clones', c.custom], ['free', c.free], ['cap', c.cap]];
  if (c.tier) cells.push(['plan', c.tier]);
  cells.push(['ours', c.mine], ['skyrim', c.skyrim], ['orphans', c.orphan], ['stock', c.stock]);
  for (const [k, v] of cells) {
    const s = document.createElement('span');
    const b = document.createElement('b'); b.textContent = k + ' ';
    s.append(b, document.createTextNode(String(v ?? '—')));
    meta.append(s);
  }
  body.append(meta);

  if (c.capIsEstimate)
    body.append(say('Free slots are an ESTIMATE: this service reports no quota, so this is ' +
                    'voices.account_cap minus the clones actually on the account. The clone count is ' +
                    'real; the cap is a configured belief, and it has been wrong before.', 'warn'));

  body.append(say('Voices marked skyrim or stock cannot be deleted from here at all — not with force, ' +
                  'not by any request this panel can make. (The Inworld account is shared with the ' +
                  'Skyrim project; the guard holds on every service.)'));

  // Orphans first: an untagged clone nothing maps to is exactly what you came here to prune, and it
  // is the only class where the answer is usually "delete it".
  const order = { orphan: 0, 'in-use': 1, cyberpunk: 2, skyrim: 3, stock: 4 };
  const rows = [...r.voices].sort((a, b) =>
    (order[a.class] ?? 9) - (order[b.class] ?? 9) ||
    (a.displayName || '').localeCompare(b.displayName || ''));

  const table = document.createElement('div');
  table.className = 'vremote';
  // Stock is 261 rows of somebody else's product catalogue. Summarised, never enumerated.
  for (const v of rows) {
    if (v.class === 'stock') continue;
    const row = document.createElement('div');
    row.className = 'vremote-row ' + v.class;
    const nm = document.createElement('span'); nm.className = 'nm';
    nm.textContent = v.displayName || '(no name)';
    const cl = document.createElement('span'); cl.className = 'cls'; cl.textContent = v.class;
    const id = document.createElement('span'); id.className = 'vid'; id.textContent = v.voiceId;
    row.append(nm, cl, id);
    if (!v.deletable) {
      const lock = document.createElement('span'); lock.className = 'lock'; lock.textContent = 'protected';
      row.append(lock);
    }
    table.append(row);
  }
  body.append(table);
  if (c.stock) body.append(say(c.stock + " of Inworld's own stock voices are on this account and are " +
                               'not listed here. They are not yours and cost no slot.'));
}
