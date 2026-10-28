// npcs.js — EVERY NPC, in one list.
//
// Three stores feed it and they have different ids: the authored cast (data/characters/*.prompt), the
// rest of the shipped roster (a Character record and nothing written), and everyone V has kept
// (persisted_npcs, via /api/situations). That half used to be reachable only from the Promoted NPCs
// tab, which meant a promoted crowd body — the people this mod exists to make — had no row in the
// list of everybody. They do now; that tab stays the place their situation is EDITED.
'use strict';

import { $, h3, kv } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';
import { routeHash } from '../core/route.js';
import { defaultPhase, phaseBar, phaseSheet, phasesOf, pickPhase, pickedPhase, writePhase } from './npcPhases.js';
import { openCorrect, openNew } from './npc-new-profile.js';
import { askMind, mindBusy, renderMind } from './npc-mind.js';
import { voiceSampleWindow } from '../core/store.js';
import { beginVoicePane, button, isCurrentVoicePane, leaveVoicePane, play, renderGameLines,
         stopVoicePlayback } from './vo-lines.js';

export const MARKUP = `
    <div class="card side npc-list">
      <div class="card-head">
        <span>CAST</span><span class="right" id="npc-count">0</span>
        <button class="npc-edit" id="npc-new-profile" type="button"
                title="Somebody near V: a new sheet from your words, or theirs corrected">+ NEW PROFILE</button>
      </div>
      <input id="npc-filter" type="search" placeholder="filter cast…" autocomplete="off">
      <div class="near" id="npc-rows"></div>
    </div>
    <div class="card grow npc-detail" id="npc-detail">
      <div class="card-head"><span id="npc-title">SELECT A CHARACTER</span>
        <span class="right" id="npc-file"></span>
        <span class="npc-verb-said" id="npc-verb-said"></span>
        <button class="npc-edit" id="npc-summon" type="button" hidden
                title="A body of them in front of V, standing -- someone kept keeps their saved look. Replaces a copy of ours already out.">SUMMON</button>
        <button class="npc-edit" id="npc-unsummon" type="button" hidden
                title="Removes the body of theirs we put in the world. The game's own body is left alone, and SUMMON brings them back.">UNSUMMON</button>
        <button class="npc-edit" id="npc-mind-dump" type="button" hidden
                title="Everything their next turn is given, and why: the sheet, the story trace, live quest facts, memory and the context. The CET Mind panel's dump.">MIND DUMP</button></div>
      <div class="npc-tabs" id="npc-tabs" hidden>
        <button class="npc-tab on" data-pane="prompt">PROMPT</button>
        <button class="npc-tab" data-pane="voice">VOICE</button>
        <button class="npc-tab" data-pane="equip">EQUIPMENT</button>
        <button class="npc-tab" data-pane="progress">PROGRESS</button>
        <button class="npc-tab" data-pane="memory">MEMORIES</button>
        <button class="npc-edit" id="npc-edit" type="button" hidden>EDIT</button>
        <button class="npc-edit" id="npc-correct" type="button" hidden
                title="Tell the model what is true about them; it changes only that, and you accept it">CORRECT</button>
      </div>
      <div class="npc-body" id="npc-body">
        <p class="empty">The authored personas in <code>data/characters/</code>. This is the sheet
          the Brain actually loads for a turn — not a second description kept beside it.</p>
      </div>
      <div class="npc-body" id="npc-voice" hidden></div>
      <div class="npc-body" id="npc-equip" hidden></div>
      <div class="npc-body" id="npc-progress" hidden></div>
      <div class="npc-body" id="npc-memory" hidden></div>
      <div class="npc-body" id="npc-mind" hidden></div>
    </div>`;

// The EDIT button. Declared in MARKUP so check_js can see its id, then MOVED into the gloss row on
// every render -- so this handle is what keeps it alive across `body.textContent = ''`.
let editBtn = null;
let correctBtn = null;   // moved beside EDIT on every render, held for the same reason
// EDIT MODE, tracked rather than inferred from the DOM. Two things need it: setPane must not put the
// EDIT button back while a form is open, and a click on another character must not silently bin
// unsaved prose. `editFields` is the live map so both can ask what has actually been typed.
let npcEditing = false;
let editFields = null;

export function wire() {
  $('npc-filter').oninput = (e) => { N.filter = e.target.value; renderNpcList(); };
  for (const b of $('npc-tabs').querySelectorAll('.npc-tab')) {
    b.onclick = () => setPane(b.dataset.pane);
  }
  // Grabbed ONCE, while it is still where MARKUP put it. Every later reference goes through this
  // handle, because the button spends the rest of its life inside #npc-body, which is cleared and
  // rebuilt on each open.
  editBtn = $('npc-edit');
  editBtn.onclick = () => startEdit();
  // A landed sheet reloads the list so a new person has a row, then opens them.
  const landed = async (id) => { await loadNpcs(); openNpc(id); };
  $('npc-new-profile').onclick = () => openNew({ onDone: landed });
  correctBtn = $('npc-correct');
  correctBtn.onclick = () => {
    if (!N.selected || !N.profile || blockedByEdit()) return;
    openCorrect({ npcId: N.selected, profile: N.profile, phase: N.phase || '', onDone: landed });
  };
  $('npc-summon').onclick   = () => sendVerb('bring');
  $('npc-unsummon').onclick = () => sendVerb('unsummon');
  $('npc-mind-dump').onclick = () => dumpMind();
  paintVerbs();
}

// MIND DUMP: filed under the kept id when a kept row merged into this one, as its memories are.
function dumpMind() {
  const key = N.selected;
  if (!key) return;
  const listed = (N.rows || []).find((n) => n.npcId === key);
  setPane('mind');
  askMind(key, (listed && listed.keptId) || key, (listed && listed.name) || '', () => {
    if (N.pane === 'mind' && N.selected === key) renderMind($('npc-mind'), key);
    paintVerbs();
  });
}

// ---------------------------------------------------------------------------------------------
// SUMMON / UNSUMMON -- the `bring` and `unsummon` roster verbs over /api/action, the party strip's
// route. The POST answers QUEUED; the outcome is an `action` frame on the SSE feed, matched by id.
// Kept per npcId, so one person's answer never shows under another's name.
// ---------------------------------------------------------------------------------------------

const VERB_WAIT_MS = 10000;     // an answer that never comes (a load clears the DLL's slot) expires
let verbFlight = null;          // { id, npcId, at } -- ONE: the DLL holds a single slot
const verbSaid = new Map();     // npcId -> { text, bad }

function paintVerbs() {
  const said = $('npc-verb-said');
  if (!said) return;
  for (const btnId of ['npc-summon', 'npc-unsummon']) {
    const btn = $(btnId);
    if (!btn) continue;
    btn.hidden = !N.selected;
    btn.disabled = verbFlight !== null;
  }
  const mind = $('npc-mind-dump');
  if (mind) {
    mind.hidden = !N.selected;
    mind.disabled = !!N.selected && mindBusy(N.selected);
  }
  const s = N.selected ? verbSaid.get(N.selected) : null;
  said.textContent = s ? s.text : '';
  said.title = s ? s.text : '';
  said.className = 'npc-verb-said' + (s && s.bad ? ' bad' : '');
}

function sayForVerb(npcId, text, bad) {
  verbSaid.set(npcId, { text, bad: !!bad });
  paintVerbs();
}

async function sendVerb(verb) {
  const id = N.selected;
  if (!id || verbFlight) return;
  // A KEPT ROW MERGED INTO A CAST ONE files under the kept id; that is the row Carried rebuilds from,
  // and so the id the body it made is filed under. A ROSTER ROW WITH NO SHEET is only a record, and
  // the record is the recipe -- its key alone has none, or can name somebody else's sheet.
  const listed = (N.rows || []).find((n) => n.npcId === id);
  const npcId = (listed && listed.keptId) ||
                (listed && listed.noProfile && !listed.keptOnly && listed.record) || id;
  const at = Date.now();
  verbFlight = { id: null, npcId: id, at };
  sayForVerb(id, 'asking…', false);
  let r;
  try {
    r = await postJSON('api/action', { verb, npcId });
  } catch (e) {
    verbFlight = null;
    sayForVerb(id, 'the panel could not reach the mod — is the game running?', true);
    return;
  }
  if (r && r.ok && r.id) {
    verbFlight = { id: r.id, npcId: id, at };
    sayForVerb(id, 'queued', false);
    setTimeout(() => {
      if (!verbFlight || verbFlight.at !== at) return;
      verbFlight = null;
      sayForVerb(id, 'no answer from the game — it may have been dropped', true);
    }, VERB_WAIT_MS);
    return;
  }
  verbFlight = null;
  sayForVerb(id, r && r.busy ? 'another command is still running — try again'
                             : ((r && r.error) || 'the mod refused that'), true);
}

/** An `action` frame off the SSE feed. Another tab's click, or the party strip's, is not ours. */
export function onActionResult(ev) {
  if (!ev || !ev.id || !verbFlight || verbFlight.id !== ev.id) return;
  const id = verbFlight.npcId;
  verbFlight = null;
  sayForVerb(id, ev.said || (ev.ok ? 'done' : 'failed'), !ev.ok);
}

// ---------------------------------------------------------------------------------------------
// editing the three prose fields
// ---------------------------------------------------------------------------------------------

// THE THREE THAT ARE PROSE. Everything else on a sheet is structured -- actions are a list the
// resolver validates, `voice` is a mapping, `aliases` decide what the NPC answers to -- and a free
// textarea is the wrong tool for all of them. These three are paragraphs a person writes, which is
// exactly what a textarea is for, and they are the ones that change how someone SOUNDS.
const EDITABLE = [
  ['backstory',      'backstory'],
  ['personality',    'personality'],
  ['speaking_style', 'speaking style'],
];

// Is there unsaved typing? Compared against the sheet as loaded, so re-typing the original text
// counts as clean -- the question is whether anything would be LOST, not whether keys were pressed.
function editDirty() {
  if (!npcEditing || !editFields || !N.profile) return false;
  const shown = N.shown || N.profile;   // the phase's sheet, which is what the boxes were filled from
  for (const [key] of EDITABLE) {
    const el = editFields[key];
    if (!el) continue;
    const was = typeof shown[key] === 'string' ? shown[key] : '';
    if (el.textContent !== was) return true;
  }
  return false;
}

// Refuses to leave an edit with unsaved changes, and SAYS SO. Called by the row click, which is the
// one path out of edit mode that was unguarded -- a refused save keeps the buffer and cancel is
// deliberate, but clicking the next name in the cast list silently binned 400 words.
function blockedByEdit() {
  if (!editDirty()) return false;
  const bar = document.querySelector('.npc-edit-status');
  if (bar) {
    bar.textContent = 'unsaved changes — save or cancel first';
    bar.classList.add('bad');
  }
  return true;
}

function startEdit() {
  const p = N.profile;
  const id = N.selected;
  if (!p || !id) return;

  const body = $('npc-body');

  // IN PLACE. The pane is NOT rebuilt: the gloss, the meta line, the aliases, the actions and the
  // other-fields dump all stay exactly where they were, and only the three prose blocks become
  // typeable. Rebuilding into a form meant losing the context you were reading a second ago, and
  // moving every line on screen to say "you may now type".
  npcEditing = true;
  const fields = {};
  editFields = fields;
  for (const [key, label] of EDITABLE) {
    let el = body.querySelector('[data-field="' + key + '"]');
    if (!el) {
      // The read view skips an empty field, which would leave nothing to click on for a sheet that
      // has never had (say) a backstory. Edit mode is the one place the empty ones must exist.
      const wrap = document.createElement('div');
      const h = document.createElement('h3'); h.textContent = label;
      el = document.createElement('div');
      el.className = 'txt'; el.dataset.field = key;
      wrap.append(h, el);
      body.append(wrap);
    }
    // plaintext-only keeps a paste from bringing markup in with it; `true` is the fallback for a
    // browser that does not know the newer value, and textContent is what we read back either way.
    //
    // TRY/CATCH, NOT A COMPARISON. The contentEditable setter THROWS SyntaxError on a value the
    // engine does not recognise -- it does not quietly keep the old one -- so the obvious
    // `set it, then check whether it took` never reaches its own fallback. The throw escaped
    // startEdit before the bar was added and before the button was hidden, so on such a browser
    // pressing EDIT did nothing at all: no form, no message, button still sitting there.
    try {
      el.contentEditable = 'plaintext-only';
    } catch (e) {
      el.contentEditable = 'true';
    }
    el.spellcheck = true;
    el.classList.add('editing');
    fields[key] = el;
  }

  const bar = document.createElement('div');
  bar.className = 'npc-edit-bar';

  // WHERE THE SAVE WILL LAND, said before they type rather than after they press save. A cast member
  // is a file on disk; a promoted body is a row in the save. Those have different consequences and
  // the panel should not make somebody guess which one they are about to change.
  const where = document.createElement('span');
  where.className = 'npc-edit-where';
  where.textContent = (p._source === 'persisted_npcs'
    ? 'saves to persisted_npcs.persona — live next turn'
    : 'saves to data/characters/' + (p._file || '') + ' — live next turn, .bak kept')
    + (phasesOf(p).length ? ' · phase ' + (N.phase || defaultPhase(p)) : '');

  const save = document.createElement('button');
  save.type = 'button'; save.className = 'npc-btn-save'; save.textContent = 'SAVE';
  const cancel = document.createElement('button');
  cancel.type = 'button'; cancel.className = 'npc-btn-cancel'; cancel.textContent = 'CANCEL';
  const status = document.createElement('span');
  status.className = 'npc-edit-status';
  bar.append(save, cancel, status, where);
  // AT THE TOP, not the bottom: these sheets run past the fold, and a save button below a 1,300
  // character backstory is a save button nobody can see while they are typing in it.
  body.prepend(bar);
  fields[EDITABLE[0][0]].focus();

  // Editing hides the button that started it: a second EDIT on top of an open form would rebuild it
  // and silently drop whatever had been typed.
  if (editBtn) editBtn.hidden = true;
  if (correctBtn) correctBtn.hidden = true;

  // RE-OPEN RATHER THAN RESTORE. Both paths go back to the server instead of re-rendering from
  // N.profile, so what you see afterwards is what is STORED -- including anything the write
  // normalised on the way in, and including a change somebody else made while the form was open.
  cancel.onclick = () => { npcEditing = false; editFields = null; openNpc(id); };

  save.onclick = async () => {
    save.disabled = true; cancel.disabled = true;
    status.textContent = 'saving…';
    status.classList.remove('bad');

    // The WHOLE sheet with three fields replaced: SetProfile replaces rather than merges, so a
    // partial post would delete everything it left out. The reader's own annotations ride along and
    // the server strips them -- see StripReaderKeys.
    //
    // textContent, and neither of the other two: innerText folds whitespace, and the markup-setting
    // one would ship whatever a paste smuggled in. (Naming it here would trip this file's own
    // source rule in test_npc_voice_pane.mjs, which greps for it and cannot tell code from prose.)
    // Into the phase being drawn: its own entry, or the top level for the default phase's inherited prose.
    const edits = {};
    for (const [key] of EDITABLE) edits[key] = fields[key].textContent;
    const sheet = writePhase(p, N.phase || '', edits);

    let r;
    try {
      r = await postJSON('api/npc/profile', { npcId: id, profile: sheet });
    } catch (e) {
      r = { ok: false, error: String((e && e.message) || e) };
    }
    if (r && r.ok) { npcEditing = false; editFields = null; openNpc(id); return; }

    // KEEP THE FORM AND THE TYPING. A refusal is the one moment somebody has unsaved prose in a box,
    // and re-rendering the read view here would throw it away to show them an error about it.
    status.textContent = (r && r.error) || 'the save was refused';
    if (r && Array.isArray(r.missing) && r.missing.length) {
      status.textContent += ' (' + r.missing.join(', ') + ')';
    }
    status.classList.add('bad');
    save.disabled = false; cancel.disabled = false;
  };
}

// Which pane is showing. Kept ACROSS a selection change on purpose: clicking through the cast while
// looking at voices should keep showing voices, not throw you back to the sheet every row.
function setPane(pane) {
  N.pane = pane;
  // Leaving the voice pane stops its audio: switching to PROMPT used to leave a clip playing with no
  // control anywhere on screen. Also invalidates any in-flight render, so a slow probe cannot append
  // into a pane nobody is looking at and then be shown stale on the way back.
  if (pane !== 'voice') leaveVoicePane();
  // Leaving the EQUIPMENT pane stops its poll: the archive read is asynchronous, so the pane polls
  // until it lands, and an interval left running would keep firing at a tab nobody is looking at.
  if (pane !== 'equip') stopEquipPoll();
  // Same rule for PROGRESS: a fight moves the numbers, so the pane polls while it is looked at and
  // not a second longer.
  if (pane !== 'progress') stopProgressPoll();
  // A memory read still in flight must not paint a pane that has been left.
  if (pane !== 'memory') ++memGen;
  for (const b of $('npc-tabs').querySelectorAll('.npc-tab')) {
    b.classList.toggle('on', b.dataset.pane === pane);
  }
  $('npc-body').hidden     = pane !== 'prompt';
  $('npc-voice').hidden    = pane !== 'voice';
  $('npc-equip').hidden    = pane !== 'equip';
  $('npc-progress').hidden = pane !== 'progress';
  $('npc-memory').hidden   = pane !== 'memory';
  $('npc-mind').hidden     = pane !== 'mind';   // no tab: MIND DUMP in the header opens it
  // The sheet is what PROMPT shows, so that is the only pane the button belongs on -- and only when
  // there IS a sheet: a record-only body has nothing to edit and an offer to edit nothing is worse
  // than no offer.
  // ...and NOT while a form is open. Leaving the prompt pane and coming back used to bring the
  // button back UNDER the still-open save bar, and pressing it prepended a SECOND bar with its own
  // SAVE/CANCEL.
  if (editBtn) editBtn.hidden = !(pane === 'prompt' && N.profile && !npcEditing);
  if (correctBtn) correctBtn.hidden = !(pane === 'prompt' && N.profile && !npcEditing);
  // The voice pane is fetched only when it is looked at -- /api/voice is three joins and the game VO
  // lookup builds a 65,974-line catalog on first use.
  if (pane === 'voice' && N.selected) renderVoicePane(N.selected);
  if (pane === 'equip' && N.selected) startEquipPoll(N.selected);
  if (pane === 'progress' && N.selected) startProgressPoll(N.selected);
  if (pane === 'memory' && N.selected) renderMemoryPane(N.selected);
  if (pane === 'mind' && N.selected) renderMind($('npc-mind'), N.selected);
}

// Which tabs a row offers: a row with no sheet has nothing for PROMPT, VOICE or PROGRESS to show.
function showTabsFor(hasSheet) {
  for (const b of $('npc-tabs').querySelectorAll('.npc-tab')) {
    b.hidden = !hasSheet && b.dataset.pane !== 'equip' && b.dataset.pane !== 'memory';
  }
  $('npc-tabs').hidden = false;
}

// ---------------------------------------------------------------------------
// MEMORIES — one person's memories under every key they were filed under
// (docs/design/npc-memory-panel.md). Read on open and on REFRESH; nothing polls.

let memGen = 0;
const MEM = { id: '', offset: 0, limit: 50, flash: '', editor: null };

const fixedOr = (v, d) => (v != null && Number.isFinite(Number(v)) ? Number(v).toFixed(d) : '—');

// created_ts is wall-clock seconds. game_ts has no calendar the browser can read, so it is not dated.
function wallTime(ts) {
  const n = Number(ts);
  if (!Number.isFinite(n) || n <= 0) return '—';
  const d = new Date(n * 1000);
  const p = (x) => String(x).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
}

async function renderMemoryPane(id) {
  if (MEM.id !== id) { MEM.id = id; MEM.offset = 0; }
  const gen = ++memGen;
  const host = $('npc-memory');
  host.textContent = '';
  const wait = document.createElement('div');
  wait.className = 'txt dim';
  wait.textContent = 'reading their memories…';
  host.append(wait);

  // A kept row can file under a different id than the list row it merged into.
  const listed = (N.rows || []).find((n) => n.npcId === id);
  const kept = (listed && listed.keptId) || '';
  let data;
  try {
    data = await getJSON(`api/npc/memories?id=${encodeURIComponent(id)}&kept=${encodeURIComponent(kept)}`
                       + `&limit=${MEM.limit}&offset=${MEM.offset}`);
  } catch (e) {
    data = { error: String((e && e.message) || e) };
  }
  if (gen !== memGen || N.selected !== id) return;
  renderMemories(host, data);
}

function memPage(delta) {
  MEM.offset = Math.max(0, MEM.offset + delta);
  if (MEM.id) renderMemoryPane(MEM.id);
}

export function renderMemories(host, data) {
  host.textContent = '';
  MEM.editor = null;   // it was inside what was just cleared
  const line = (cls, text) => {
    const d = document.createElement('div');
    d.className = cls;
    d.textContent = text;
    host.append(d);
    return d;
  };
  if (!data || data.error) {
    line('txt', 'Could not read their memories: ' + ((data && data.error) || 'no answer'));
    return;
  }

  const keys = (Array.isArray(data.keys) ? data.keys : []).filter(Boolean);
  const live = new Set(keys.filter((k) => k.live).map((k) => k.key));
  // A total the server did not send is not zero.
  const known = data.total != null && Number.isFinite(Number(data.total));
  const total = known ? Number(data.total) : 0;

  const head = document.createElement('div');
  head.className = 'mem-head';
  const sum = document.createElement('span');
  sum.textContent = known ? `${total} ${total === 1 ? 'memory' : 'memories'}` : 'memories: —';
  const refresh = document.createElement('button');
  refresh.className = 'vbtn';
  refresh.textContent = 'REFRESH';
  refresh.onclick = () => { if (MEM.id) renderMemoryPane(MEM.id); };
  const liveKeys = (Array.isArray(data.liveKeys) && data.liveKeys.length) ? data.liveKeys
                 : (data.liveKey ? [data.liveKey] : []);
  const add = document.createElement('button');
  add.className = 'vbtn mem-new-btn';
  add.textContent = 'NEW MEMORY';
  add.disabled = liveKeys.length === 0;
  add.title = liveKeys.length ? `write a memory into ${liveKeys.join(' or ')}'s store`
                              : 'no key to file a memory under';
  add.onclick = () => toggleNewMemory(head, liveKeys);
  head.append(sum, add, refresh);
  host.append(head);

  // WHICH KEYS ANSWERED. An old key's memories are real but recall never reads them, and the pane
  // must not let them pass for what the NPC will bring up.
  if (keys.length) {
    const chips = document.createElement('div');
    chips.className = 'chips mem-keys';
    for (const k of keys) {
      const c = document.createElement('span');
      c.className = 'chip ' + (k.live ? 'live' : 'old');
      c.textContent = `${k.key} · ${k.rows ?? 0}` + (k.live ? '' : ' · not recalled');
      c.title = k.live ? 'the game files under this key today, and recall reads it'
                       : `an older key (${k.why}): these memories exist, the game does not recall them`;
      chips.append(c);
    }
    host.append(chips);
  }
  if (data.note) line('txt dim', data.note);
  if (MEM.flash) { line('txt mem-flash', MEM.flash); MEM.flash = ''; }

  const picks = forgetBar();
  host.append(picks.bar);
  renderHistory(host, data.history, picks);

  const cols = Array.isArray(data.columns) ? data.columns : [];
  const rows = (Array.isArray(data.rows) ? data.rows : []).filter(Array.isArray);
  const get = (r, name) => { const i = cols.indexOf(name); return i >= 0 ? r[i] : null; };
  if (rows.length) {
    const t = document.createElement('table');
    t.className = 'gr-table npc-mem-table';
    const tr0 = document.createElement('tr');
    for (const h of ['', 'when', 'kind', 'emotion', 'imp', 'recalled', 'memory']) {
      const th = document.createElement('th');
      th.textContent = h;
      tr0.append(th);
    }
    t.append(tr0);
    for (const r of rows) {
      const key = get(r, 'npc_id');
      const old = key != null && !live.has(key);
      const tr = document.createElement('tr');
      if (old) tr.className = 'gr-implied';
      const pickTd = document.createElement('td');
      const pick = { npcId: String(key ?? ''), id: Number(get(r, 'id')) };
      pickTd.append(pickBox((on) => picks.toggle('memories', `${pick.npcId}#${pick.id}`, pick, on)));
      tr.append(pickTd);
      const cells = [wallTime(get(r, 'created_ts')), get(r, 'kind'), get(r, 'emotion'),
                     fixedOr(get(r, 'importance'), 2), '×' + (get(r, 'recall_count') ?? 0)];
      for (const v of cells) {
        const td = document.createElement('td');
        td.textContent = v == null ? '' : String(v);
        tr.append(td);
      }
      const td = document.createElement('td');
      td.append(document.createTextNode(String(get(r, 'text') ?? '')));   // model output: text only
      if (old) {
        const k = document.createElement('span');
        k.className = 'mem-key';
        k.textContent = key;
        td.append(k);
      }
      tr.append(td);
      // THE WHOLE ROW, by column name, so the editor needs no second fetch.
      const row = {};
      cols.forEach((c, i) => { row[c] = r[i]; });
      tr.classList.add('mem-row');
      tr.title = 'click to see and edit everything in this memory';
      tr.onclick = () => toggleMemoryEditor(tr, row);
      t.append(tr);
    }
    host.append(t);
  }

  const limit  = Number(data.limit) || MEM.limit;
  const offset = Number(data.offset) || 0;
  // offset > 0 too: a REFRESH onto a smaller save can land past the end, and the pager is the way back.
  if (known && (total > limit || offset > 0)) {
    const pg = document.createElement('div');
    pg.className = 'mem-pager';
    const prev = document.createElement('button');
    prev.className = 'vbtn';
    prev.textContent = '‹ newer';
    prev.disabled = offset <= 0;
    prev.onclick = () => memPage(-limit);
    const next = document.createElement('button');
    next.className = 'vbtn';
    next.textContent = 'older ›';
    next.disabled = offset + rows.length >= total;
    next.onclick = () => memPage(limit);
    const where = document.createElement('span');
    where.textContent = rows.length ? `${offset + 1}–${offset + rows.length} of ${total}` : `0 of ${total}`;
    pg.append(prev, where, next);
    host.append(pg);
  }

  recallBox(host, liveKeys);
}

const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;

function pickBox(onChange) {
  const cb = document.createElement('input');
  cb.type = 'checkbox';
  cb.className = 'mem-pick';
  cb.checked = false;
  cb.onclick = (e) => { if (e && e.stopPropagation) e.stopPropagation(); };   // not a click on the row
  cb.onchange = () => onChange(!!cb.checked);
  return cb;
}

// WHAT GETS DELETED, picked across the history and the memories (npc-memory-panel.md §4b): one bar,
// one confirm in the page, one POST. Rebuilt with the pane, so a repaint drops the picks with the rows.
function forgetBar() {
  const picks = { memories: new Map(), lines: new Map(), summaries: new Map() };
  const bar = document.createElement('div');
  bar.className = 'mem-forget';
  const btn = document.createElement('button');
  btn.className = 'vbtn mem-forget-btn';
  const ask = document.createElement('span');
  ask.className = 'mem-confirm';
  const count = () => picks.memories.size + picks.lines.size + picks.summaries.size;
  const paint = () => {
    const n = count();
    btn.textContent = n ? `DELETE SELECTED (${n})` : 'DELETE SELECTED';
    btn.disabled = n === 0;
    ask.textContent = '';
  };
  btn.onclick = () => {
    if (!count()) return;
    const what = [];
    if (picks.memories.size) what.push(plural(picks.memories.size, 'memory', 'memories'));
    if (picks.lines.size) what.push(plural(picks.lines.size, 'conversation line', 'conversation lines'));
    if (picks.summaries.size) what.push('the running summary');
    ask.textContent = '';
    const q = document.createElement('span');
    q.textContent = `Delete ${what.join(' and ')}? It cannot be undone. `;
    const yes = document.createElement('button');
    yes.className = 'vbtn mem-confirm-yes';
    yes.textContent = 'DELETE';
    const no = document.createElement('button');
    no.className = 'vbtn';
    no.textContent = 'CANCEL';
    no.onclick = paint;
    yes.onclick = async () => {
      yes.disabled = true;
      await forget({ memories: [...picks.memories.values()], lines: [...picks.lines.values()],
                     summaries: [...picks.summaries.values()] },
                   (msg) => { ask.textContent = msg; });
    };
    ask.append(q, yes, no);
  };
  bar.append(btn, ask);
  paint();
  const toggle = (kind, key, value, on) => {
    if (on) picks[kind].set(key, value); else picks[kind].delete(key);
    paint();
  };
  return { bar, toggle };
}

// `said` gets the refusal when nothing was answered; an answer of any kind repaints with what happened.
async function forget(body, said) {
  const gen = memGen;
  let r;
  try { r = await postJSON('api/npc/forget', body); }
  catch (e) { r = { ok: false, error: String((e && e.message) || e) }; }
  if (!r || r.error || !r.memories) { said('not deleted: ' + ((r && r.error) || 'no answer')); return; }
  if (gen !== memGen) return;   // the pane moved on; the delete stands, the repaint is not ours
  MEM.flash = forgetSummary(r);
  if (MEM.id) renderMemoryPane(MEM.id);
}

export function forgetSummary(r) {
  const n = (x) => (Array.isArray(x) ? x.length : 0);
  const parts = [];
  if (n(r.memories && r.memories.deleted)) parts.push('deleted ' + plural(n(r.memories.deleted), 'memory', 'memories'));
  if (n(r.lines && r.lines.deleted)) parts.push('deleted ' + plural(n(r.lines.deleted), 'line', 'lines'));
  if (n(r.summaries && r.summaries.cleared)) parts.push('cleared the running summary');
  const refused = [r.memories, r.lines, r.summaries].flatMap((g) => (g && Array.isArray(g.refused) ? g.refused : []));
  let s = parts.length ? parts.join(', ') : 'nothing deleted';
  if (refused.length) s += ` — ${refused.length} refused: ` + refused.map((x) => x.error).join('; ');
  else s += ' — the save file keeps it once the game saves';
  return s;
}

// WHAT THE PROMPT CARRIES FROM BEFORE (§4b): the running summary and the conversation window, read as
// the turn reads them. Old words here are what the model copies, so they can be deleted too.
function renderHistory(host, history, picks) {
  const list = (Array.isArray(history) ? history : []).filter(Boolean);
  if (!list.length) return;
  const wrap = document.createElement('div');
  wrap.className = 'mem-hist';
  wrap.append(h3('what their prompt carries from before'));
  const say = (cls, text) => {
    const d = document.createElement('div');
    d.className = cls;
    d.textContent = text;
    wrap.append(d);
  };
  for (const h of list) {
    if (list.length > 1) say('txt mem-hist-key', h.key);
    if (h.note) say('txt dim', h.note);
    if (h.summary && h.summary.text) {
      const sum = document.createElement('div');
      sum.className = 'mem-summary';
      const label = document.createElement('label');
      label.append(pickBox((on) => picks.toggle('summaries', h.key, h.key, on)),
                   document.createTextNode(' running summary — select to clear it'));
      const p = document.createElement('div');
      p.className = 'mem-summary-text';
      p.textContent = h.summary.text;   // model output: text only
      sum.append(label, p);
      wrap.append(sum);
    } else {
      say('txt dim', 'no running summary');
    }
    const lines = (Array.isArray(h.lines) ? h.lines : []).filter(Boolean);
    if (!lines.length) { say('txt dim', 'no conversation lines in their window'); continue; }
    const t = document.createElement('table');
    t.className = 'gr-table npc-hist-table';
    const tr0 = document.createElement('tr');
    for (const c of ['', 'when', 'who', 'line']) {
      const th = document.createElement('th');
      th.textContent = c;
      tr0.append(th);
    }
    t.append(tr0);
    for (const l of lines) {
      const tr = document.createElement('tr');
      const pickTd = document.createElement('td');
      const pick = { npcId: String(h.key), id: Number(l.id) };
      pickTd.append(pickBox((on) => picks.toggle('lines', `${pick.npcId}#${pick.id}`, pick, on)));
      tr.append(pickTd);
      for (const v of [wallTime(l.ts), l.actor || l.kind || '', String(l.text ?? '')]) {
        const td = document.createElement('td');
        td.textContent = v;
        tr.append(td);
      }
      t.append(tr);
    }
    wrap.append(t);
  }
  host.append(wrap);
}

// WHAT RECALL WOULD PICK, over one live key -- recall reads one key per turn. A kept copy files under
// its own id beside the cast key, so with two the reader picks which body is asking.
function recallBox(host, liveKeys) {
  const wrap = document.createElement('div');
  wrap.className = 'mem-recall';
  wrap.append(h3('what would they recall for…'));
  const bar = document.createElement('div');
  bar.className = 'mem-recall-bar';
  const input = document.createElement('input');
  input.type = 'search';
  input.placeholder = 'something V might say';
  const go = document.createElement('button');
  go.className = 'vbtn';
  go.textContent = 'SCORE';
  const status = document.createElement('div');
  status.className = 'txt dim';
  const out = document.createElement('div');
  let pick = null;
  if (liveKeys.length > 1) {
    pick = document.createElement('select');
    pick.className = 'mem-recall-key';
    for (const k of liveKeys) {
      const o = document.createElement('option');
      o.value = k;
      o.textContent = k;
      pick.append(o);
    }
    bar.append(pick);
  }
  bar.append(input, go);
  wrap.append(bar, status, out);
  host.append(wrap);
  if (!liveKeys.length) { status.textContent = 'no live key to score against'; go.disabled = true; return; }
  const keyNow = () => (pick && pick.value) || liveKeys[0];
  status.textContent = `scores ${keyNow()} — the key recall reads`;
  if (pick) pick.onchange = () => { status.textContent = `scores ${keyNow()} — the key recall reads`; out.textContent = ''; };

  const run = async () => {
    const q = String(input.value || '').trim();
    if (!q) return;
    const liveKey = keyNow();
    const gen = memGen;
    status.textContent = 'scoring…';
    out.textContent = '';
    let data;
    try {
      data = await getJSON(`api/vector/explain?npcId=${encodeURIComponent(liveKey)}&q=${encodeURIComponent(q)}`);
    } catch (e) {
      if (gen === memGen) status.textContent = 'scoring failed: ' + String((e && e.message) || e);
      return;
    }
    if (gen !== memGen || liveKey !== keyNow()) return;
    renderRecall(out, status, data);
    status.textContent = `${liveKey}: ${status.textContent}`;
  };
  go.onclick = run;
  input.onkeydown = (e) => { if (e.key === 'Enter') run(); };
}

export function renderRecall(out, status, data) {
  const hits = (Array.isArray(data && data.hits) ? data.hits : []).filter(Boolean);
  const taken = hits.filter((h) => h.channel !== 'neither').length;
  let s = `${taken} of ${hits.length} would be injected`;
  if (data && data.floor != null) s += `  ·  floor ${fixedOr(data.floor, 2)}`;
  // A browser has no game clock, so recency is unanchored; a column of zeros is not "ancient".
  if (data && data.recencyAnchored === false) s += '  ·  recency unanchored (no game clock)';
  if (data && data.note) s += `  ·  ${data.note}`;
  status.textContent = s;
  out.textContent = '';
  if (!hits.length) return;

  const cols = [
    { h: 'ch',     get: (x) => x.channel },
    { h: 'cos',    get: (x) => (x.measured ? fixedOr(x.cosine, 3) : '--') },
    { h: 'rel',    get: (x) => fixedOr(x.relevance, 3) },
    { h: 'ev',     get: (x) => fixedOr(x.evidence, 2) },
    { h: 'imp',    get: (x) => fixedOr(x.importance, 2) },
    { h: 'memory', get: (x) => x.text },
  ];
  const t = document.createElement('table');
  t.className = 'gr-table vec-table';
  const head = document.createElement('tr');
  for (const c of cols) {
    const th = document.createElement('th');
    th.textContent = c.h;
    head.append(th);
  }
  t.append(head);
  for (const x of hits) {
    const tr = document.createElement('tr');
    for (const c of cols) {
      const v = c.get(x);
      const td = document.createElement('td');
      td.textContent = v == null ? '' : String(v);
      tr.append(td);
    }
    tr.className = x.channel === 'neither' ? 'gr-implied' : (x.channel === 'vector' ? 'vec-hit' : '');
    t.append(tr);
  }
  out.append(t);
}

// ---------------------------------------------------------------------------
// ONE MEMORY, OPENED (npc-memory-panel.md §4a): every field of the row, editable, and the NPCs who
// were present as chips. One editor at a time, in a row under the memory it edits.

const MEMORY_KINDS = ['experience', 'relationship', 'knowledge', 'trauma', 'joy'];

function toggleMemoryEditor(tr, row) {
  const open = MEM.editor;
  if (open) { open.remove(); MEM.editor = null; }
  if (open && open.dataset.memId === String(row.id)) return;   // a second click closes it
  const holder = document.createElement('tr');
  holder.className = 'mem-edit-row';
  holder.dataset.memId = String(row.id);
  const td = document.createElement('td');
  td.colSpan = 7;
  td.append(buildMemoryEditor(row));
  holder.append(td);
  tr.after(holder);
  MEM.editor = holder;
}

// The NEW MEMORY editor, under the pane's header. Shares MEM.editor with the row editor: one open at a time.
function toggleNewMemory(head, liveKeys) {
  const open = MEM.editor;
  if (open) { open.remove(); MEM.editor = null; }
  if (open && open.dataset.memId === 'new') return;   // a second click closes it
  const holder = document.createElement('div');
  holder.className = 'mem-new';
  holder.dataset.memId = 'new';
  holder.append(buildMemoryEditor({}, { create: true, liveKeys }));
  head.after(holder);
  MEM.editor = holder;
}

// Split a stored id list: "jackie,V,misty" -> ['jackie','V','misty'].
const idList = (csv) => String(csv || '').split(',').map((s) => s.trim()).filter(Boolean);

// `opts.create`: a new memory rather than an edit -- empty fields, filed under one of `opts.liveKeys`.
export function buildMemoryEditor(row, opts = {}) {
  const create = !!opts.create;
  const liveKeys = Array.isArray(opts.liveKeys) ? opts.liveKeys.filter(Boolean) : [];
  const box = document.createElement('div');
  box.className = 'mem-edit' + (create ? ' mem-edit-new' : '');
  let owner = String((create ? liveKeys[0] : row.npc_id) || '');

  // What was recorded and cannot be edited: when, by whose store, how often recalled.
  const facts = document.createElement('div');
  facts.className = 'mem-edit-facts';
  const recalled = Number(row.recall_count) || 0;
  facts.textContent = create
    ? 'a new memory — its game time will be the latest this save knows; recall reads it from the next turn'
    : [
      `#${row.id}`,
      `filed under ${owner}`,
      `written ${wallTime(row.created_ts)}`,
      `game time ${row.game_ts ?? '—'}`,
      `recalled ×${recalled}` + (recalled ? ` (last at game time ${row.last_recalled_game_ts})` : ''),
      `embedding ${row.embed_tag || 'none — lexical recall only'}`,
    ].join('  ·  ');
  box.append(facts);

  const field = (label, el) => {
    const wrap = document.createElement('label');
    wrap.className = 'mem-edit-field';
    const s = document.createElement('span');
    s.textContent = label;
    wrap.append(s, el);
    box.append(wrap);
    return el;
  };
  const input = (value, type) => {
    const i = document.createElement('input');
    i.type = type || 'text';
    i.value = value == null ? '' : String(value);
    return i;
  };

  const text = document.createElement('textarea');
  text.className = 'mem-edit-text';
  text.value = String(row.text ?? '');
  field('memory', text);

  const kind = document.createElement('select');
  const kinds = MEMORY_KINDS.includes(row.kind) || !row.kind ? MEMORY_KINDS : [row.kind, ...MEMORY_KINDS];
  for (const k of kinds) {
    const o = document.createElement('option');
    o.value = k;
    o.textContent = k;
    kind.append(o);
  }
  kind.value = row.kind || 'experience';
  field('kind', kind);

  const emotion = field('emotion', input(row.emotion));
  const importance = field('importance (0–1)', input(row.importance ?? 0.5, 'number'));
  importance.min = '0'; importance.max = '1'; importance.step = '0.05';
  const participants = field('names, as written', input(row.participants));
  const tags = field('tags', input(row.tags));
  const location = field('location', input(row.location));

  // WHO WAS PRESENT, as ids. The owner is always there and cannot be removed; anyone else can.
  let present = idList(row.participant_ids);
  if (owner && !present.includes(owner)) present = [owner, ...present];
  const chips = document.createElement('div');
  chips.className = 'chips mem-present';
  const paintChips = () => {
    chips.textContent = '';
    for (const id of present) {
      const c = document.createElement('span');
      c.className = 'chip' + (id === owner ? ' live' : '');
      c.dataset.id = id;
      const who = (N.rows || []).find((n) => n.npcId === id);
      c.textContent = who && who.name && who.name !== id ? `${id} (${who.name})` : id;
      if (id !== owner) {
        const x = document.createElement('button');
        x.className = 'mem-chip-x';
        x.type = 'button';
        x.textContent = '×';
        x.title = `${id} was not there`;
        x.onclick = (e) => { if (e && e.stopPropagation) e.stopPropagation(); present = present.filter((p) => p !== id); paintChips(); };
        c.append(x);
      }
      chips.append(c);
    }
  };
  paintChips();
  // TWO LIVE KEYS (a kept copy beside the cast key): the reader picks whose store it goes into, and the
  // owner chip follows.
  if (create && liveKeys.length > 1) {
    const under = document.createElement('select');
    under.className = 'mem-file-under';
    for (const k of liveKeys) {
      const o = document.createElement('option');
      o.value = k;
      o.textContent = k;
      under.append(o);
    }
    under.value = owner;
    under.onchange = () => {
      const was = owner;
      owner = String(under.value);
      present = [owner, ...present.filter((p) => p !== was && p !== owner)];
      paintChips();
    };
    field('file under', under);
  }
  field('present when it was formed', chips);

  const add = input('');
  add.placeholder = 'add an NPC id, or V';
  const listId = 'mem-npc-ids';
  add.setAttribute('list', listId);
  const options = document.createElement('datalist');
  options.id = listId;
  for (const n of [{ npcId: 'V', name: 'V' }, ...(N.rows || [])]) {
    if (!n.npcId) continue;
    const o = document.createElement('option');
    o.value = n.npcId;
    if (n.name && n.name !== n.npcId) o.label = n.name;
    options.append(o);
  }
  const addBtn = document.createElement('button');
  addBtn.className = 'vbtn';
  addBtn.type = 'button';
  addBtn.textContent = 'ADD';
  const doAdd = () => {
    const id = String(add.value || '').trim();
    if (!id || id.includes(',') || present.includes(id)) { add.value = ''; return; }
    present = [...present, id];
    add.value = '';
    paintChips();
  };
  addBtn.onclick = doAdd;
  add.onkeydown = (e) => { if (e.key === 'Enter') doAdd(); };
  const addRow = document.createElement('div');
  addRow.className = 'mem-add';
  addRow.append(add, addBtn, options);
  box.append(addRow);

  const status = document.createElement('div');
  status.className = 'txt dim mem-edit-status';
  const save = document.createElement('button');
  save.className = 'vbtn';
  save.type = 'button';
  save.textContent = 'SAVE';
  const cancel = document.createElement('button');
  cancel.className = 'vbtn';
  cancel.type = 'button';
  cancel.textContent = 'CANCEL';
  cancel.onclick = () => { if (MEM.editor) { MEM.editor.remove(); MEM.editor = null; } };
  save.onclick = async () => {
    const imp = Number(importance.value);
    if (!String(text.value).trim()) { status.textContent = 'a memory needs words'; return; }
    if (!Number.isFinite(imp) || imp < 0 || imp > 1) { status.textContent = 'importance is 0 to 1'; return; }
    const body = {
      npcId: owner, text: String(text.value), kind: String(kind.value),
      emotion: String(emotion.value), importance: imp, participants: String(participants.value),
      tags: String(tags.value), location: String(location.value), participantIds: present,
    };
    if (!create) body.id = Number(row.id);
    const gen = memGen;
    save.disabled = true;
    status.textContent = 'saving…';
    let r;
    try { r = await postJSON(create ? 'api/memory/add' : 'api/memory/edit', body); }
    catch (e) { r = { ok: false, error: String((e && e.message) || e) }; }
    save.disabled = false;
    if (!r || r.ok !== true) { status.textContent = 'not saved: ' + ((r && r.error) || 'no answer'); return; }
    if (gen !== memGen) return;   // the pane moved on; the save stands, the repaint is not ours
    MEM.flash = (create ? `added #${r.id} under ${owner}` : `saved #${row.id}`)
              + ' — the save file keeps it once the game saves';
    if (create) MEM.offset = 0;   // newest first: it is on the first page
    if (MEM.id) renderMemoryPane(MEM.id);
  };
  const buttons = document.createElement('div');
  buttons.className = 'mem-edit-buttons';
  buttons.append(save, cancel);
  if (!create) {
    // Two clicks, confirmed in the page like the bar's DELETE SELECTED.
    const del = document.createElement('button');
    del.className = 'vbtn mem-delete';
    del.type = 'button';
    del.textContent = 'DELETE';
    let armed = false;
    del.onclick = async () => {
      if (!armed) { armed = true; del.textContent = 'REALLY DELETE?'; status.textContent = 'it cannot be undone'; return; }
      del.disabled = true;
      status.textContent = 'deleting…';
      await forget({ memories: [{ npcId: owner, id: Number(row.id) }] },
                   (msg) => { status.textContent = msg; del.disabled = false; });
    };
    buttons.append(del);
  }
  buttons.append(status);
  box.append(buttons);

  // Clicks inside the editor are not clicks on the row it sits under.
  box.onclick = (e) => { if (e && e.stopPropagation) e.stopPropagation(); };
  return box;
}

// ---------------------------------------------------------------------------
// PROGRESS — what they have DONE in a fight (docs/design/combat-accounting.md).
//
// Two halves, and they answer different questions: `row` is the live store -- what is happening,
// including the fight running right now -- and `fights` is what HAPPENED, read back from the
// co-save db. A person with a row and no fights has been watched and not finished one yet.
//
// NOBODY WATCHED THEM is NOT "they did nothing", and this pane must never render the two alike:
// an empty `row` says so in words, a row of zeros says they stood through a fight and hit nothing.

let progressTimer = null;
let progressKey   = '';
let progressGen   = 0;

export function stopProgressPoll() {
  if (progressTimer) { clearInterval(progressTimer); progressTimer = null; }
  progressKey = '';
  ++progressGen;
}

function startProgressPoll(id) {
  if (progressKey === id) return;   // gated on the character, as the equipment pane is
  stopProgressPoll();
  progressKey = id;
  const gen   = ++progressGen;
  pollProgress(id, gen);
  progressTimer = setInterval(() => pollProgress(id, gen), 2000);
}

async function pollProgress(id, gen) {
  try {
    const r = await getJSON('api/combat?id=' + encodeURIComponent(id));
    if (gen !== progressGen) return;   // they clicked away mid-flight
    renderProgressPane(r);
  } catch (e) { /* the SSE light owns "is it up" */ }
}

// points + the per-type split, or '' when there is nothing to say.
function splitText(byType) {
  const parts = [];
  for (const k of Object.keys(byType || {})) parts.push(k + ' ' + Math.round(byType[k]));
  return parts.length ? ' (' + parts.sort().join(', ') + ')' : '';
}

function tallyRow(host, label, t) {
  const line = document.createElement('div');
  line.className = 'prog-line';
  const b = document.createElement('b');
  b.textContent = label + ' ';
  line.append(b);
  const hits = Number(t.hits || 0), took = Number(t.hitsTaken || 0), miss = Number(t.misses || 0);
  if (!hits && !took && !miss) {
    line.append(document.createTextNode('nothing — watched, never hit and never hit back'));
    host.append(line);
    return;
  }
  const bits = ['dealt ' + Math.round(t.dealt || 0) + splitText(t.byType) + ' over ' + hits];
  if (took)  bits.push('taken ' + Math.round(t.taken || 0) + ' over ' + took);
  if (miss)  bits.push('missed ' + miss);
  if (Number(t.killingBlows || t.kills || 0)) bits.push('kills ' + (t.killingBlows || t.kills));
  // A hit whose damage would not read is not a zero -- the same distinction the store draws.
  if (Number(t.unreadDamage || t.unread || 0)) {
    bits.push('damage unread on ' + (t.unreadDamage || t.unread));
  }
  line.append(document.createTextNode(bits.join(' · ')));
  host.append(line);
}

export function renderProgressPane(r) {
  const host = $('npc-progress');
  if (!host) return;
  host.textContent = '';

  const row    = (r && r.row) || {};
  const fights = (r && Array.isArray(r.fights)) ? r.fights : [];
  const xp     = (r && r.xp) || null;

  // LEVEL FIRST, and it is DERIVED -- every launch recomputes it from the filed fights, so nothing
  // here is a number somebody could have edited. NOTHING SPENDS IT YET: the rung ladder, the style
  // pick and the re-mint are companion-progression.md's and none of them are built, so this says so
  // rather than implying a follower is getting stronger.
  if (xp) {
    const head = document.createElement('div');
    head.className = 'prog-level';
    const lv = document.createElement('b');
    // THE RUNG LEADS, because it is the thing that would change them; the level is how it was paid
    // for. "earned" and not "is" -- a rung is banked and applied at a re-mint (npc-remint.md).
    lv.textContent = (xp.rung ? String(xp.rung) : 'level ' + Number(xp.level || 0));
    head.append(lv, document.createTextNode(
      (xp.rung ? '  (earned, level ' + Number(xp.level || 0) + ')' : '')
      + '  ' + Math.round(xp.into || 0) + ' / ' + Math.round(xp.span || 0) + ' xp'
      + '  ·  ' + Math.round(xp.xp || 0) + ' total over ' + Number(xp.fights || 0) + ' fight(s)'));
    host.append(head);

    if (xp.style) {
      const st = document.createElement('div');
      st.className = 'prog-line dim';
      // WHAT THE COLUMNS CANNOT SAY. Sniper, shotgunner and melee are all physical; what separates
      // them is range, which nothing records. Saying "physical" and admitting it is not settled
      // beats naming one of the three and being wrong two ways out of three.
      st.textContent = 'fights ' + String(xp.style)
                     + (xp.styleSettled === false
                        ? ' — not settled: ranged and melee both read as physical' : '')
                     + (xp.archetype ? '  →  ' + String(xp.archetype) : '');
      host.append(st);
    }

    const bar = document.createElement('div');
    bar.className = 'prog-bar';
    const fill = document.createElement('div');
    fill.className = 'prog-bar-fill';
    // A width, not a count: the fraction is the server's, already clamped to [0,1].
    fill.style.width = Math.round(Math.max(0, Math.min(1, Number(xp.frac) || 0)) * 100) + '%';
    bar.append(fill);
    host.append(bar);

    const note = document.createElement('div');
    note.className = 'prog-line dim';
    note.textContent = 'Derived from the filed fights on every read — nothing spends it yet, and a '
                     + 'named character levels with V regardless.';
    host.append(note);
  }

  // NO ROW AT ALL. Said in words, because a grid of zeros here would read as "they fought and did
  // nothing" -- which is a different fact and a much worse one to be wrong about.
  if (!row.known) {
    const p = document.createElement('p');
    p.className = 'empty';
    p.textContent = 'Nobody has watched them fight. A follower is watched for as long as they walk '
                  + 'with V; anyone else only while an Attack is running.';
    host.append(p);
    if (!fights.length) return;
  }

  if (row.known) {
    host.append(h3('this fight'));
    tallyRow(host, 'now', row.thisFight || {});
    host.append(h3('since the session began'));
    tallyRow(host, 'total', row.lifetime || {});
    if (row.lastTarget) {
      const last = document.createElement('div');
      last.className = 'prog-line dim';
      const age = Number(row.ageMs);
      last.textContent = 'last hit ' + row.lastTarget
                       + (Number.isFinite(age) ? ' — ' + Math.round(age / 1000) + 's ago' : '');
      host.append(last);
    }
  }

  host.append(h3('fights on record (' + fights.length + ')'));
  if (!fights.length) {
    const p = document.createElement('p');
    p.className = 'empty';
    p.textContent = 'No finished fight has been filed for them yet. A fight is written when V drops '
                  + 'out of combat.';
    host.append(p);
    return;
  }
  // Newest first, as the store returns them.
  fights.forEach((f, i) => tallyRow(host, '#' + (fights.length - i), f));
}

// ---------------------------------------------------------------------------

// `list` is the cast as the server sorted it; `rows` is that merged with `kept`. Everything below
// reads `rows` — `list` is kept apart so a failed kept-roster read cannot look like a short cast.
export const N = { list: null, kept: null, keptNote: '', rows: null, fav: null,
                   filter: '', selected: null, pane: 'prompt', profile: null,
                   // /api/npcs/check: {broken:[{file,error}], missing:{file -> [keys]}}, or null
                   // before it has answered. Null means UNCHECKED and must never read as "fine".
                   lint: null };

// THE LINTER, and why its loudest output is about rows that are NOT in the list.
//
// A sheet that does not parse is dropped by ListProfiles -- it keeps only what `is_object()`
// (NpcApi.cpp) -- so a broken profile does not appear here as a bad row, it appears as NOBODY. That
// is indistinguishable from a character who was never authored, which is why this note goes above
// the list and names the files: the absence is the symptom and the note is the only thing that can
// explain it.
//
// The second half is quieter still. A sheet can parse perfectly and have lost a key the prompt
// reads -- rename `backstory` and system.tpl's `{{ profile.backstory }}` throws, RenderSystem
// catches it, and the WHOLE persona becomes a name-only stub. Nothing logs that. Those rows do
// exist, so they get marked in place.
async function checkProfiles() {
  let r;
  try {
    r = await getJSON('api/npcs/check');
  } catch (e) {
    // Unchecked, not clean -- and SAID, not swallowed. A 500 out of the sweep and "it has not
    // answered yet" both draw nothing, so without this line they are the same event to a reader.
    console.warn('[npcs] profile lint failed, sheets left unchecked:', (e && e.message) || e);
    N.lint = null;
    return;
  }
  const broken = [], missing = {};
  for (const f of r.files || []) {
    if (f.ok === false) broken.push({ file: f.file, error: f.error || 'does not parse' });
    else if (f.missing && f.missing.length) missing[f.file] = f.missing;
  }
  N.lint = { broken, missing };
}

export async function loadNpcs() {
  // BOTH AT ONCE, AND NEITHER CAN TAKE THE OTHER DOWN. /api/situations answers "no memory store on
  // this host" on a panel served without one, and 5,900 cast rows are still worth showing; the cast
  // failing is the one that leaves nothing to draw.
  const [cast, kept] = await Promise.allSettled([getJSON('api/npcs'), getJSON('api/situations')]);

  // Not awaited with the two above: it re-reads 122 files and nothing on screen waits for it. It
  // re-renders when it lands. A failure leaves N.lint null, which draws no note at all -- the right
  // silence, because "I could not check" is not "they are all fine".
  checkProfiles().then(() => { if (N.rows) renderNpcList(); });

  if (cast.status !== 'fulfilled') {
    // An empty cast and a failed fetch must not look identical.
    const e = cast.reason;
    const host = $('npc-rows');
    if (host) {
      host.textContent = '';
      const t = document.createElement('div');
      t.className = 'txt';
      t.textContent = 'Could not load the cast: ' + String((e && e.message) || e) +
                      ' — click NPCs again to retry.';
      host.append(t);
    }
    if ($('npc-count')) $('npc-count').textContent = '0';
    return;
  }
  N.list = cast.value;

  // NOT READ and NOBODY KEPT are different answers, so the note is carried rather than swallowed —
  // an empty kept section with no explanation reads as "you have promoted no one".
  N.keptNote = '';
  if (kept.status !== 'fulfilled') {
    N.kept = [];
    N.keptNote = 'kept roster not read: ' + String((kept.reason && kept.reason.message) || kept.reason);
  } else if (kept.value && kept.value.ok) {
    N.kept = kept.value.npcs || [];
  } else {
    N.kept = [];
    N.keptNote = 'kept roster not read: ' + ((kept.value && kept.value.error) || 'no reason given');
  }

  N.rows = mergeRoster(N.list, N.kept);
  renderNpcList();
}

// ---------------------------------------------------------------------------
// favorites — one reader's shortlist of a 5,900-row list
//
// IN THE BROWSER, ON PURPOSE. A panel-local preference does not need a route, a CSRF check and a
// game-closed DLL deploy to change; the cost is that it is per-browser, which for a shortlist of
// who you are working on today is the right trade.
const FAV_KEY = 'ncn.npc.favorites';

function readFavorites() {
  let raw;
  try { raw = localStorage.getItem(FAV_KEY); }
  catch (e) {
    console.warn('[npcs] favorites unreadable, storage is blocked: ' + String((e && e.message) || e));
    return [];
  }
  if (!raw) return [];
  let list;
  try { list = JSON.parse(raw); }
  catch (e) {
    console.warn('[npcs] favorites are not JSON, starting empty: ' + String((e && e.message) || e));
    return [];
  }
  return Array.isArray(list) ? list.filter((x) => typeof x === 'string' && x) : [];
}

function favSet() {
  if (!N.fav) N.fav = new Set(readFavorites());
  return N.fav;
}

export function toggleFavorite(id) {
  const f = favSet();
  if (f.has(id)) f.delete(id); else f.add(id);
  // SAID OUT LOUD WHEN IT DOES NOT STICK. A star that lights up and is gone on reload, silently, is
  // worse than one that refuses.
  try { localStorage.setItem(FAV_KEY, JSON.stringify([...f])); }
  catch (e) {
    console.warn('[npcs] favorite not saved, storage is blocked: ' + String((e && e.message) || e));
  }
  return f.has(id);
}

// Tests drive the list twice with different storage; without this the first Set survives into the
// second run and the second's fixture is never read.
export function resetFavoritesForTests() { N.fav = null; }

// ---------------------------------------------------------------------------

// EVERY NPC IN ONE LIST. Merged on npcId, then on an UNAMBIGUOUS name, then on the kept row's
// Character RECORD — persisted_npcs keys an authored character by whichever of their four ids the
// promoting code held, so id-only matching listed a few of the cast twice, once with their sheet
// and once as a kept stranger. Ambiguity merges nothing on any axis: showing the wrong person's
// home is worse than showing none.
//
// The record pass is for the sheets that DECLARE an npcId the runtime does not key on — Panam's
// sheet says Character.Panam and everything downstream says `panam`, and her name is empty here, so
// she matched on neither and listed twice with `carried` on the half that had no sheet.
export function mergeRoster(cast, kept) {
  const rows = (cast || []).map((n) => ({ ...n }));
  const byId = new Map();
  const nameCount = new Map();
  for (const r of rows) {
    if (r.npcId) byId.set(r.npcId, r);
    const nm = r.name || '';
    if (nm) nameCount.set(nm, (nameCount.get(nm) || 0) + 1);
  }
  const byName = new Map();
  for (const r of rows) {
    const nm = r.name || '';
    if (nm && nameCount.get(nm) === 1) byName.set(nm, r);
  }

  for (const k of (kept || [])) {
    const id = k.npcId;
    if (!id) continue;
    const hit = byId.get(id)
             || (k.name ? byName.get(k.name) : null)
             || (k.record ? byId.get(k.record) : null);
    if (hit) {
      // THE HIT IS SPENT, NOT THE KEY THAT FOUND IT. Entity ids repeat across saves and one person
      // can be persisted under two spellings, so a row already merged into must be unreachable by
      // every route — otherwise the second kept row overwrites the first's home and one of them
      // vanishes. Two people shown is a question somebody can answer; one person shown is not.
      if (hit.npcId) byId.delete(hit.npcId);
      if (hit.name)  byName.delete(hit.name);
      if (k.name)    byName.delete(k.name);
      hit.kept     = true;
      hit.keptId   = id;          // the id their carried row files under, when it is not the cast's
      hit.carried  = !!k.carried;
      hit.tier     = k.tier || '';
      hit.homeProse = k.homeProse || '';
      continue;
    }
    const row = { npcId: id, name: k.name || id, aliases: [],
                  kept: true, carried: !!k.carried,
                  tier: k.tier || '', homeProse: k.homeProse || '',
                  // NEITHER A SHEET NOR A RECORD. `noProfile` routes the click to EQUIPMENT, which
                  // is the half of the panel that can answer for a crowd body; `keptOnly` is what
                  // tells the row apart from a roster entry that simply has nothing written.
                  noProfile: true, keptOnly: true };
    byId.set(id, row);
    rows.push(row);
  }
  return rows;
}

// The order somebody reads this list in, top to bottom. Carried first because they are the people V
// chose to keep with them; favorites next because they are the people you chose; the cast after
// that, and the 5,700 rows nobody wrote a line for last, exactly where they were.
const SECTION = {
  carried:  'kept — carried across saves',
  favorite: 'favorites',
  cast:     'the authored cast',
  seen:     'met, kept in place — session-only',
  lead:     'leads — equipment only',
  quest:    'quest characters — equipment only',
  minor:    'minor characters — equipment only',
  rest:     'other',
};

// Pure, so the ordering is testable without a DOM. A row lands in exactly one section: `taken`
// carries it, and the last rule is a catch-all — a row matching nothing must still be reachable
// rather than silently dropped from a list whose whole point is that it holds everybody.
export function sectionize(rows, fav) {
  const out = [];
  const taken = new Set();
  const take = (key, pick) => {
    const got = [];
    for (const r of rows) { if (!taken.has(r) && pick(r)) { taken.add(r); got.push(r); } }
    if (got.length) out.push({ key, heading: SECTION[key], rows: got });
  };
  take('carried',  (r) => !!r.carried);
  take('favorite', (r) => !!(fav && fav.has(r.npcId)));
  take('cast',     (r) => !r.noProfile);
  take('seen',     (r) => !!r.keptOnly);
  for (const tier of ['lead', 'quest', 'minor']) {
    take(tier, (r) => r.noProfile && (r.prominence || 'minor') === tier);
  }
  take('rest', () => true);
  return out;
}

// WHO WILL ACTUALLY SPEAK, at a glance. The old badge said "VO" whenever a voiceId existed, which
// answered a less useful question than it looked like: it could not tell a curated cast voice from a
// pool clone that will age out, and it was read off voice_ids.json, so a pool voice showed nothing
// at all. `voicePool` now comes from the same registry the Brain resolves against.
//
// Every row gets an icon, INCLUDING the silent ones. An absent badge is ambiguous -- it reads as
// "unknown" as easily as "no voice" -- and "this character has no voice" is the single most useful
// thing this list can tell you. A dim hollow mark says it out loud.
const VOICE_MARK = {
  static:  ['◉', 'cast voice — curated, never evicted'],
  dynamic: ['◐', 'pool voice — on-demand clone, evicted when the pool fills'],
  pinned:  ['◈', 'pinned in the profile — not managed by the Voices tab, invisible to the prune tools'],
};

function voiceIcon(n) {
  const el = document.createElement('span');
  // A KEPT-ONLY ROW HAS NO VOICE COLUMN TO READ. /api/situations does not carry one, and "no voice"
  // must not draw the same mark as "not asked" — unreadable is not absent.
  const [glyph, help] = n.keptOnly
    ? ['·', 'voice not carried on this list — nothing read either way']
    : (VOICE_MARK[n.voicePool] || ['○', 'no voice — speaks with the default']);
  el.className = 'vo ' + (n.keptOnly ? 'unread' : (n.voicePool || 'none'));
  el.textContent = glyph;
  // The voiceId belongs in the tooltip, not the row: it is 45 characters of workspace prefix and
  // would push every name out of a 300px column.
  el.title = n.voiceId ? help + '\n' + n.voiceId : help;
  return el;
}

// THE ROW'S END IS THE FAVORITE. It is the only clickable thing in this list that does not mean
// "open this person", so it stops the event — otherwise starring somebody also selects them and the
// pane you were reading is replaced by whoever you just filed.
function favIcon(n, fav) {
  const on = fav.has(n.npcId);
  const el = document.createElement('span');
  el.className = 'fav' + (on ? ' on' : '');
  el.textContent = on ? '★' : '☆';
  el.title = on ? 'in favorites — click to remove' : 'add to favorites';
  el.onclick = (e) => {
    if (e && e.stopPropagation) e.stopPropagation();
    toggleFavorite(n.npcId);
    // STARRING SOMEBODY MOVES THEIR ROW, so the list has to be rebuilt -- but rebuilding it drops
    // the scroll with it, and filing somebody 3,000 rows down should not throw you back to the top.
    // A filter change still resets, which is right: that is a different list.
    const host = $('npc-rows');
    const at = host ? host.scrollTop : null;
    renderNpcList();
    if (host && typeof at === 'number') host.scrollTop = at;
  };
  return el;
}

function npcRow(n, fav) {
  const row = document.createElement('div');
  row.className = 'npc-row' + (n.isDefault ? ' fallback' : '') +
                  (N.selected === n.npcId ? ' on' : '');
  const nm = document.createElement('span');
  nm.className = 'nm';
  // default.prompt is the fallback every unauthored body lands on, not a person. Say so rather than
  // listing it as one more member of the cast.
  nm.textContent = n.isDefault ? (n.name || 'default') + '  (fallback)' : (n.name || n.npcId);
  // NO SHEET, BUT A RECORD. ~460 of the cast are people the game ships with no authored persona --
  // there is nothing to say about who they are, and their equipment reads exactly the same. A kept
  // body has neither, and saying "equipment only (…)" with an empty record would read as a fault.
  if (n.noProfile) {
    row.classList.add('no-sheet');
    nm.title = n.keptOnly
      ? 'kept in persisted_npcs, no sheet in data/characters/' + (n.homeProse ? '\n' + n.homeProse : '')
      : 'no persona sheet — equipment only (' + (n.record || '') + ')';
  }
  // A sheet that PARSES but has lost a key the prompt reads. Marked in place, because unlike a
  // broken one this character does have a row.
  const lost = N.lint && n.file && N.lint.missing[n.file];
  if (lost) {
    row.classList.add('lint-warn');
    nm.title = 'this sheet is missing ' + lost.join(', ') +
               ' — it loads, and the prompt reads those keys';
  }
  row.append(voiceIcon(n), nm, favIcon(n, fav));
  row.onclick = () => { if (!blockedByEdit()) openNpc(n.npcId); };
  return row;
}

export function renderNpcList() {
  if (!N.rows) return;
  const q = N.filter.trim().toLowerCase();
  const rows = N.rows.filter((n) => !q ||
    (n.name || '').toLowerCase().includes(q) ||
    (n.npcId || '').toLowerCase().includes(q) ||
    (n.aliases || []).some((a) => String(a).toLowerCase().includes(q)));

  $('npc-count').textContent = rows.length + (rows.length !== N.rows.length ? '/' + N.rows.length : '');
  const host = $('npc-rows');
  host.textContent = '';

  // ABOVE EVERYTHING, including the kept note: this one explains why somebody you are looking for
  // is not in the list below at all. Only rendered when there IS a broken sheet.
  if (N.lint && N.lint.broken.length) {
    const t = document.createElement('div');
    t.className = 'npc-note bad';
    const one = N.lint.broken.length === 1;
    const h = document.createElement('b');
    h.textContent = N.lint.broken.length + (one ? ' sheet does not parse — it is' : ' sheets do not parse — they are') +
      ' missing from this list, not from the cast:';
    t.append(h);
    for (const b of N.lint.broken) {
      const line = document.createElement('div');
      line.className = 'npc-note-line';
      line.textContent = b.file + ' — ' + b.error;
      t.append(line);
    }
    host.append(t);
  }

  // WHY THE KEPT NOTE IS AT THE TOP: it explains the absence of the section directly beneath it.
  if (N.keptNote) {
    const t = document.createElement('div');
    t.className = 'npc-note';
    t.textContent = N.keptNote;
    host.append(t);
  }

  // Headings mark where each section starts, so a long list reads as "who you carry, who you picked,
  // the cast, then the people behind them" rather than as one undifferentiated wall.
  const fav = favSet();
  for (const sec of sectionize(rows, fav)) {
    const h = document.createElement('div');
    h.className = 'npc-sep';
    h.textContent = sec.heading + '  ' + sec.rows.length;
    host.append(h);
    for (const n of sec.rows) host.append(npcRow(n, fav));
  }
}

export async function openNpc(id) {
  npcEditing = false;
  editFields = null;
  N.selected = id;
  renderNpcList();
  paintVerbs();

  // `noProfile` MEANS "NO FILE", NOT "NOTHING WRITTEN", and reading it as the second is what made a
  // promoted NPC show an empty pane. Their sheet is real -- PersonaForge synthesised it -- it just
  // lives in persisted_npcs.persona rather than in data/characters/, and /api/npc now answers from
  // either. So the short-circuit that used to skip the request for every noProfile row is gone: ask,
  // and fall back to the record-only pane below only when the server really has nothing.
  const listed = (N.rows || []).find((n) => n.npcId === id);

  // The record-only pane, for somebody with a game record and no sheet in either place.
  const showRecordOnly = () => {
    N.profile = null;
    $('npc-title').textContent = (listed && listed.name) || id;
    // WHERE THIS ROW CAME FROM. A record for a roster entry; for a kept body there is no record to
    // name, so say the store instead rather than leaving the corner blank and unexplained.
    $('npc-file').textContent = (listed && (listed.record ||
      (listed.keptOnly ? (listed.carried ? 'persisted_npcs · carried' : 'persisted_npcs') : ''))) || '';
    // THE SAME TEARDOWN A TAB SWITCH DOES. Setting the three `hidden` flags by hand skipped
    // leaveVoicePane(), so clicking one of these rows left a voice clip
    // playing with no control on screen and let an in-flight probe paint into a hidden pane.
    leaveVoicePane();
    // ...and PROGRESS with them: left running, its 2s poll repaints the LAST character's damage
    // under this one's name, which is the same bug this block already documents for the voice clip.
    stopProgressPoll();
    $('npc-body').hidden = true;
    $('npc-voice').hidden = true;
    $('npc-progress').hidden = true;
    // EQUIPMENT and MEMORIES only; the pane you were on is kept when it is one of those two.
    showTabsFor(false);
    const pane = N.pane === 'memory' ? 'memory' : 'equip';
    for (const b of $('npc-tabs').querySelectorAll('.npc-tab')) {
      b.classList.toggle('on', b.dataset.pane === pane);
    }
    $('npc-equip').hidden  = pane !== 'equip';
    $('npc-memory').hidden = pane !== 'memory';
    if (pane === 'memory') { stopEquipPoll(); renderMemoryPane(id); }
    else { ++memGen; startEquipPoll(id); }
  };

  let p;
  try {
    p = await getJSON('api/npc?id=' + encodeURIComponent(id));
  } catch (e) {
    // NOT SILENT. With the mod down this used to highlight the row and change nothing, leaving the
    // PREVIOUS character's sheet on screen under the new highlight -- the panel showing one person's
    // prose under another person's name.
    if (N.selected !== id) return;
    // 404 IS AN ANSWER, NOT A FAULT: the server looked in both places and neither has a sheet. That
    // is an ordinary state for the ~460 cast rows that are a game record and nothing more, and it
    // must not read as "the mod is down". Anything else genuinely is a failure and says so.
    if (e && e.status === 404) { showRecordOnly(); return; }
    $('npc-title').textContent = id;
    $('npc-tabs').hidden = true;
    // THE SAME FAILURE THIS BLOCK EXISTS TO PREVENT, REINTRODUCED BY A SECOND PANE. This path never
    // reaches setPane, so the EQUIPMENT poll kept running on the PREVIOUS character and repainted
    // their components under the new character's name every two seconds. Worse, the error below was
    // written into #npc-body while that pane was still hidden, so nobody ever saw it. Stop the poll
    // and show the failure wherever the reader is actually looking.
    stopEquipPoll();
    stopProgressPoll();   // the third pane, same rule: it polls and this path never reaches setPane
    ++memGen;             // and a memory read for the last character must not land after this
    const body = N.pane === 'equip' ? $('npc-equip')
               : N.pane === 'progress' ? $('npc-progress')
               : N.pane === 'memory' ? $('npc-memory') : $('npc-body');
    body.textContent = '';
    const t = document.createElement('div');
    t.className = 'txt';
    t.textContent = 'Could not load this character: ' + String((e && e.message) || e);
    body.append(t);
    N.profile = null;
    return;
  }

  // THE LATE ANSWER LOSES. Two clicks inside one request window could otherwise leave N.profile
  // holding the FIRST character while the list highlights the second -- and the voice pane reads
  // N.profile, so a mark would be filed under the wrong npcId while the title said someone else.
  // The voice pane's generation cannot cover this: it orders renderVoicePane against itself, never
  // openNpc against itself.
  if (N.selected !== id) return;

  // A 200 that still says no. The route 404s today so the catch above owns this, but a caller that
  // stops doing that must not silently render an error object as a persona.
  if (!p || p.ok === false) { showRecordOnly(); return; }

  N.profile = p;
  // ONE PERSON, MORE THAN ONE SELF: the sheet below is the picked phase's, merged as the brain merges it; N.profile
  // stays the file, so a save writes back into the right place (npcPhases.js).
  const raw = p;
  N.phase = pickedPhase(id, raw);
  const merged = phaseSheet(raw, N.phase);
  N.shown = merged.sheet;
  p = merged.sheet;
  // A prose block this phase does not set is the top level's: said on the heading, so an edit's reach is plain.
  const inherited = (key) => N.phase && N.phase !== defaultPhase(raw) && !merged.own.has(key);
  $('npc-title').textContent = p.name || id;
  // WHICH SOURCE ANSWERED. A file says its filename; a promoted body's sheet is not a file, and
  // saying so is the difference between "synthesised and carried in the save" and a blank corner.
  $('npc-file').textContent = p._file ||
    (p._source === 'persisted_npcs'
      ? (p._carried ? 'persisted_npcs · carried · synthesised' : 'persisted_npcs · synthesised')
      : '');
  showTabsFor(true);
  setPane(N.pane);

  const body = $('npc-body');
  body.textContent = '';

  // `field` names the sheet key this block came from, and only the editable three pass one. It is
  // what lets edit mode find these exact divs and make them typeable WITHOUT rebuilding the pane --
  // the alternative was replacing the whole body with a form, which threw away the gloss, the meta,
  // the actions and everything else you were reading a moment ago.
  const para = (label, text, cls, field) => {
    if (!text) return;
    const wrap = document.createElement('div');
    if (cls) wrap.className = cls;
    if (label) { const h = document.createElement('h3'); h.textContent = label; wrap.append(h); }
    const t = document.createElement('div');
    t.className = 'txt';
    if (field) t.dataset.field = field;
    t.textContent = text;      // textContent: authored prose, never markup
    wrap.append(t);
    body.append(wrap);
  };

  // THE GLOSS LINE CARRIES THE EDIT BUTTON. It used to sit in the tab row, where it read as a
  // fourth pane; this puts it on the character's own header line instead, at the right.
  //
  // The button is declared in MARKUP (so check_js can see its id) and MOVED here on every render.
  // `editBtn` holds it across `body.textContent = ''` -- without that handle the clear would drop
  // the only copy and $('npc-edit') would answer null from then on.
  {
    const row = document.createElement('div');
    row.className = 'gloss-row';
    const g = document.createElement('div');
    g.className = 'gloss'; g.textContent = p.gloss || '';
    row.append(g);
    if (editBtn) row.append(editBtn);
    if (correctBtn) row.append(correctBtn);
    body.append(row);
  }
  if (phasesOf(raw).length) {
    body.append(phaseBar(raw, N.phase, (ph) => {
      if (blockedByEdit()) return;
      pickPhase(id, ph);
      openNpc(id);
    }));
  }

  const meta = document.createElement('div');
  meta.className = 'meta';
  // The sheet says WHICH LIST the voice came from too. "voice <45-char id>" alone cannot tell you
  // whether it is about to be evicted out from under this character.
  const voiceCell = p._voiceId ? (p._voiceId + '  (' + (p._voicePool || '?') + ')') : 'none';
  const bits = [['id', p._npcId], ['sex', p.sex],
                ['age', (p.age === 0 ? '—' : p.age)], ['born', bornCell(p)], ['voice', voiceCell]];
  for (const [k, v] of bits) {
    if (v === undefined || v === null || v === '') continue;
    const s = document.createElement('span');
    const b = document.createElement('b'); b.textContent = k + ' ';
    s.append(b, document.createTextNode(String(v)));
    meta.append(s);
  }
  body.append(meta);

  if (Array.isArray(p.aliases) && p.aliases.length) {
    const wrap = document.createElement('div');
    const h = document.createElement('h3'); h.textContent = 'also called';
    const chips = document.createElement('div'); chips.className = 'chips';
    for (const a of p.aliases) {
      const c = document.createElement('span'); c.className = 'chip'; c.textContent = a;
      chips.append(c);
    }
    wrap.append(h, chips); body.append(wrap);
  }

  // $note is the author telling you how this persona goes WRONG. It is the most useful line on the
  // sheet when a character starts drifting, so it gets its own treatment rather than being buried.
  para('how it drifts', p.$note, 'note');
  const head = (label, key) => (inherited(key) ? label + ' · from the top level' : label);
  para(head('backstory', 'backstory'),           p.backstory,     '', 'backstory');
  para(head('personality', 'personality'),       p.personality,   '', 'personality');
  para(head('speaking style', 'speaking_style'), p.speaking_style, '', 'speaking_style');

  // NO ACTION CHIPS. A sheet has not decided the menu since 2026-09-16 -- every verb carries its own
  // offer condition, so the menu is a property of the TURN and belongs on the AI tab, not here.
  // `available_actions` is deliberately absent from `known` below: a sheet still carrying one is a
  // leftover, and it should surface as an unrecognised field rather than be drawn as a setting.
  // docs/design/action-offer-conditions.md

  para('written from', p.$source, 'src');

  // Anything the renderer above does not know about, verbatim. A sheet that gains a field should
  // show it immediately rather than waiting for this function to learn about it.
  // `_source` and `_carried` are the READER's annotations and are already drawn in the corner, so
  // they are known here rather than dumped again as unrecognised fields. `_edited` is deliberately
  // NOT in this set: a sheet somebody rewrote by hand should say so where it cannot be missed.
  const known = new Set(['name', 'npcId', 'aliases', 'gloss', 'age', 'sex', 'backstory',
                         'personality', 'speaking_style', '$note', '$source', 'birthday', '_birthday',
                         'ok', '_file', '_npcId', '_voiceId', '_voicePool', '_source', '_carried']);
  const rest = {};
  for (const k of Object.keys(p)) if (!known.has(k)) rest[k] = p[k];
  if (Object.keys(rest).length) {
    const wrap = document.createElement('div');
    const h = document.createElement('h3'); h.textContent = 'other fields';
    const pre = document.createElement('pre');
    pre.textContent = JSON.stringify(rest, null, 1);
    wrap.append(h, pre); body.append(wrap);
  }
}

// ---------------------------------------------------------------------------
// VOICE PANE
//
// What this character will sound like and where it came from -- and the game lines to make one from:
// mark them, then clone or re-clone from the mark through the provisioner a turn uses. A re-clone
// replaces their voice; whether the old one is deleted is decided server-side (voice::RetireReplaced).

// A voice is four separate things and every "why does she sound wrong" is one of them missing. The
// row's `state` names which, so say it in words rather than making the reader join it themselves.
const STATE_SAYS = {
  static:        'a curated cast voice — nothing evicts it but a person',
  dynamic:       'a pool clone, made on demand — the pool evicts the least recently used',
  'sample-only': 'audio exists but no clone was ever made from it — they speak in the default voice',
  unmapped:      'no voice and no sample — they speak in the default voice',
};

// Sourced `birthday` first, else the server's drawn `_birthday`; the flags say how far to trust it.
export function bornCell(p) {
  const b = (p.birthday && typeof p.birthday === 'object') ? p.birthday : p._birthday;
  if (!b || !b.date) return '';
  if (b.drawn) return b.date + '  (drawn)';
  const doubt = [];
  if (!b.day_confirmed) doubt.push('day');
  if (!b.year_confirmed && /^\d{4}-/.test(b.date)) doubt.push('year');
  return b.date + (doubt.length ? '  (' + doubt.join(' + ') + ' unconfirmed)' : '')
       + (b.note ? '  — ' + b.note : '');
}

// The pane's player, decoder and line picker live in vo-lines.js, shared with the Voices tab.
export { stopVoicePlayback };
export { resetDecoderStateForTests } from './vo-lines.js';

export async function renderVoicePane(npcId) {
  const host = $('npc-voice');
  host.textContent = '';

  // ONE status line for the pane, wired before anything can fail, so every button has somewhere to
  // report to. It sits at the top rather than beside the button that failed: the thing that goes
  // wrong most often -- the mod is not running -- is about the pane, not about one clip.
  const note = document.createElement('div');
  note.className = 'vo-note';
  host.append(note);
  const gen = beginVoicePane(note);
  const stale = () => !isCurrentVoicePane(gen);

  // SAY WHAT IT IS DOING, from the first frame. This pane was blank while it worked, and a blank
  // pane and a broken one look the same -- especially on the first open of a session, where the
  // catalog build behind /api/vo/lines reads two voiceovermaps and hashes 65,974 paths.
  const loading = document.createElement('div');
  loading.className = 'vo-loading';
  loading.textContent = 'reading the voice mapping';
  host.append(loading);

  const p = N.profile || {};
  // TWO CANDIDATE KEYS, because on this cast they are not the same string and only one of them has
  // a voice. Measured against the real profiles: of 118 sheets, exactly ONE npcId matches a key in
  // voice_ids.json, while FIFTEEN file stems do -- `Character.mq306_aaron` vs `aaron`. The runtime
  // injects the npcId, so a mapping filed under the stem is reachable only through
  // VoiceRegistry::SetKeyAliases, which is the same shape as the victor / victor_vector case.
  //
  // So ask both and SAY WHICH ANSWERED. Guessing one would either report "no voice" for a character
  // who has one, or show a voice the runtime cannot reach -- and those need opposite fixes.
  // The npcId is authoritative -- it is what the runtime injects -- but on this cast it is usually
  // NOT the string the voice is filed under. The candidates are the sheet's OWN identity strings, and
  // deliberately not the filename: `judy.json` and `Aaron.json` happen to match, `PanamPalmer.json`
  // does not, and a heuristic that is right two times in three is worse than one that says so.
  // MEASURED, not guessed, against the 118 sheets and the 34 keys in voice_ids.json:
  //   npcId alone           1
  //   + aliases            27
  //   + name, first tokens 29
  // No single field works. Panam's voice is under `panam` while her id is `Character.Panam`, her file
  // is `PanamPalmer.json` and her aliases are ["Panam","Palmer"]; Aaron's is under `aaron` while his
  // aliases are ["Aaron Waines","Waines"] and only his NAME matches. So try every identity string the
  // sheet carries, id first because that is the one the runtime actually injects.
  //
  // THIS IS A UI-SIDE GUESS AND IT TOPS OUT AT 29. The mapping it is reconstructing already exists at
  // runtime -- VoiceRegistry::SetKeyAliases, built by EntityResolver -- and the panel cannot see it.
  // The durable fix is /api/npc returning the key it resolved with; until then this errs toward
  // finding a voice and SAYING which spelling found it, rather than reporting silence.
  const idKey = p._npcId || npcId;
  const firstToken = (s) => String(s || '').trim().split(/\s+/)[0];
  const raw = [idKey, ...(Array.isArray(p.aliases) ? p.aliases : []), p.name,
               firstToken(p.name), ...(Array.isArray(p.aliases) ? p.aliases.map(firstToken) : [])];
  const seen = new Set();
  const candidates = [];
  for (const c of raw) {
    const s = String(c || '').trim();
    if (!s || seen.has(s.toLowerCase())) continue;
    seen.add(s.toLowerCase());
    candidates.push(s);
  }

  // Keeps the server's reason instead of flattening every failure to null -- `row.error` was
  // unreachable before, so a route that answered with a specific complaint always printed the
  // generic "the voice API did not answer".
  let rowWhy = '';
  const ask = async (k) => {
    try {
      return await getJSON('api/voice?key=' + encodeURIComponent(k));
    } catch (e) {
      rowWhy = String((e && e.message) || e);
      return null;
    }
  };
  let row = null, key = idKey, viaAlias = false;
  for (const c of candidates) {
    // LOWERCASED. The route folds case now, as VoiceRegistry does, but a sheet's `name` and `aliases`
    // are capitalised display strings, and one spelling per candidate is what the dedupe above counts.
    const r = await ask(c.toLowerCase());
    if (r && r.ok && r.voiceId) {
      row = r; key = c.toLowerCase();
      viaAlias = (key !== idKey.toLowerCase());
      break;
    }
    if (!row) row = r;   // keep the first answer, so an id that IS known but voiceless still reports
  }

  if (stale()) return;   // another character was picked while those probes were out
  loading.remove();

  // --- what they will sound like -------------------------------------------
  const head = document.createElement('div');
  head.append(h3('voice'));
  const meta = document.createElement('div');
  meta.className = 'meta';
  if (!row || !row.ok) {
    // A key the voice API does not know is a different answer from a key with no voice, and only one
    // of them is about this character.
    kv(meta, 'key', key);
    kv(meta, 'status', (row && row.error) || rowWhy || 'no voice is mapped to any spelling of this name');
  } else {
    kv(meta, 'key', row.key || key);
    kv(meta, 'state', row.state || '—');
    if (row.displayName) kv(meta, 'name', row.displayName);
    if (row.pool)        kv(meta, 'pool', row.pool);
    if (row.voiceId)     kv(meta, 'id', row.voiceId);
  }
  head.append(meta);

  if (row && row.ok) {
    const says = STATE_SAYS[row.state];
    if (says) {
      const t = document.createElement('div');
      t.className = 'txt dim';
      t.textContent = says;
      head.append(t);
    }
    // THE SILENT-NPC WARNING. A voice filed under the file stem is not reachable from the id the
    // runtime injects unless an alias bridges them -- so this character can look voiced here and
    // still speak in the default voice in game. That is the failure nothing logs.
    if (viaAlias) {
      const w = document.createElement('div');
      w.className = 'txt';
      w.textContent = 'Filed under "' + key + '", but the runtime injects "' + idKey +
                      '". Unless an alias bridges those, this voice is not reached in game.';
      const wrap = document.createElement('div');
      wrap.className = 'note';
      wrap.append(w);
      head.append(wrap);
    }
    const bar = document.createElement('div');
    bar.className = 'chips';
    if (row.voiceId) {
      // A FRESH LINE, NOT A LOCAL FILE -- and what it costs depends on who speaks, so the label reads
      // the service. Blaming Inworld for a local server's silence sends somebody to a key they lack.
      const svc = voiceSampleWindow().service;
      const local = svc === 'http';
      button(bar, '▶ hear this voice', 'go', async () => {
        const r = await postJSON('api/voices/preview', { key: row.key || key });
        if (!r || !r.ok)
          throw new Error((r && r.error) || (svc || 'the voice service') + ' returned no audio');
        await play(r.mime, r.audioB64);
      }).title = local
        ? 'synthesises one line on the speech server — nothing is billed'
        : 'synthesises one line through ' + (svc || 'the voice service') +
          ' — a real API call on the shared account';
    }
    // TO THE VOICES TAB, on the key this voice is filed under: where it is heard beside the others
    // and changed. Only for a key that tab knows -- it opens a key it has no row for as an error.
    button(bar, '✎ edit', '', async () => { location.hash = routeHash('voices', row.key || key); })
      .title = 'open this voice on the Voices tab — hear it, or change it';
    head.append(bar);
  }
  host.append(head);

  // --- the sample it was made from -----------------------------------------
  const sampleWrap = document.createElement('div');
  sampleWrap.append(h3('sample'));
  if (row && row.ok && row.hasSample && row.sample) {
    const m = document.createElement('div');
    m.className = 'meta';
    kv(m, 'file', row.sample.file);
    if (row.sample.seconds) kv(m, 'seconds', row.sample.seconds.toFixed(2));
    if (row.sample.lines)   kv(m, 'lines', row.sample.lines);
    kv(m, 'bytes', row.sample.bytes);
    sampleWrap.append(m);
  } else {
    const t = document.createElement('div');
    t.className = 'txt dim';
    // voices.samples_dir is EMPTY by default and that is the intended state, so "no sample" must not
    // read as a fault. The lines below are where a sample would come from now.
    t.textContent = 'No extracted sample on disk — voices.samples_dir is empty by default. ' +
                    'The game’s own lines below are the sample source.';
    sampleWrap.append(t);
  }
  host.append(sampleWrap);

  // --- the game's own VO for this character --------------------------------
  await renderGameLines(host, { gen, idKey, candidates, row, key,
                                repaint: () => renderVoicePane(npcId), scroller: host });
}

// ---------------------------------------------------------------------------
// EQUIPMENT PANE
//
// THREE SOURCES, AND THE VALUE IS THE DISAGREEMENT (docs/design/npc-outfit-management.md):
//
//   cold    what this look CONSISTS of -- the authored baseline      the archives
//   filed   what we WANT, durably                                    persisted_npcs
//   live    what is on her RIGHT NOW                                 the body
//
// Agreement is the boring case, so this renders the disagreement rather than a list of clothes: one
// row per component, three cells, and the reading the server drew from whichever pair it could.
//
// `live` IS READ BY THE GAME THREAD, once per request, when their body is loaded near V (npc-kit.md
// §4.7); otherwise the column reads "?" with the reason on the chip. cold+filed is a COMPLETE answer on
// its own -- it catches a hide filed against a component the look does not contain with no body at all.
//
// A DASH AND A QUESTION MARK ARE DIFFERENT ANSWERS. `—` is "the source says it is not there"; `?` is
// "we could not ask". Collapsing them is this repo's oldest failure -- one unreadable body told the
// model a dressed woman was naked -- so they never share a glyph, a colour, or a tooltip.
//
// IT POLLS because the archive read is asynchronous: the first GET starts it and answers with the
// filed half, a later one collects the components. Closing the pane stops the poll.

const EQUIP_POLL_MS = 2000;

let equipTimer = null;
let equipKey   = '';
// Which look the reader is BROWSING, '' = the one the row has filed. Cleared with the character:
// an appearance name belongs to one template, so carrying it across would ask for a look the next
// character does not have.
let equipShowing = '';
// Which render is current. A poll in flight when the reader clicks another character must not paint
// the old answer into the new pane -- the same guard the voice pane keeps for its probes.
let equipGen   = 0;

export function stopEquipPoll() {
  if (equipTimer) { clearInterval(equipTimer); equipTimer = null; }
  equipKey = '';
  equipShowing = '';
  ++equipGen;
}

function startEquipPoll(id) {
  // Gated on the CHARACTER, not the timer: a settled pane has no timer, and reading that as "not
  // started" made every click on the tab re-fetch and wipe the pane.
  if (equipKey === id) return;
  stopEquipPoll();
  equipKey = id;
  const gen = ++equipGen;
  // SAY SO BEFORE THE FIRST ANSWER. pollEquip is async and renderEquipPane is what clears the pane,
  // so until it returns the reader is looking at the PREVIOUS character's components under this
  // character's name -- or, on a first open, at nothing at all. Neither reads as "working on it".
  renderEquipLoading(id);
  // Armed by the answer, not here: the first poll decides whether anything is left to wait for.
  pollEquip(id, gen);
}

// The pane between clicking a character and the first answer. Named, because "blank" and "empty
// wardrobe" are the two things this pane must never be confused about.
function renderEquipLoading(id) {
  const host = $('npc-equip');
  if (!host) return;
  host.textContent = '';
  const t = document.createElement('div');
  t.className = 'vo-loading';   // the panel's existing loading idiom, not a second one
  t.textContent = 'reading the archives for ' + id + '…';
  host.append(t);
}

async function pollEquip(id, gen) {
  let r;
  try {
    r = await getJSON('api/outfit?key=' + encodeURIComponent(id) +
                      (equipShowing ? '&appearance=' + encodeURIComponent(equipShowing) : ''));
  } catch (e) {
    if (gen !== equipGen) return;
    renderEquipFailure(String((e && e.message) || e));
    // Keep asking: the mod being down is the one state that fixes itself.
    armEquipTimer(id, gen);
    return;
  }
  if (gen !== equipGen) return;
  renderEquipPane(r);
  // Settled means stop: rendering wipes the pane, and with nothing pending nothing can change on its
  // own. Re-armed rather than stopped for good -- browsing another look is pending again.
  if (r && r.ok !== false && r.pending !== true) stopEquipTimer();
  else armEquipTimer(id, gen);
}

// The interval alone -- stopEquipPoll() also forgets which character is shown.
function stopEquipTimer() {
  if (equipTimer) { clearInterval(equipTimer); equipTimer = null; }
}

function armEquipTimer(id, gen) {
  if (equipTimer || gen !== equipGen) return;
  equipTimer = setInterval(() => pollEquip(id, gen), EQUIP_POLL_MS);
}

function renderEquipFailure(msg) {
  const host = $('npc-equip');
  if (!host) return;
  host.textContent = '';
  const t = document.createElement('div');
  t.className = 'txt';
  t.textContent = 'Could not read this character’s outfit: ' + msg;
  host.append(t);
}

// A cell renders as its value, a dash, or a question mark — and the three are never the same glyph.
//
// UNKNOWN IS THE DEFAULT, not `known === false`. A cell shape missing the flag entirely used to fall
// through to the confident dash, which is the one direction OutfitApi.h forbids: a panel and a DLL
// that skew by a version would start asserting "she is not wearing it" from a field that never
// arrived. Absent has to be claimed explicitly.
const KNOWN_VALUE_CLASS = { ok: 'ok', worn: 'worn', hidden: 'hidden' };
function equipCell(cell, absentWord) {
  const s = document.createElement('span');
  const c = (cell && typeof cell === 'object') ? cell : {};
  if (c.known !== true) {
    s.className = 'eq-cell unknown';
    s.textContent = '?';
    s.title = 'we could not ask this source';
  } else if (!c.v) {
    s.className = 'eq-cell absent';
    s.textContent = '—';
    s.title = absentWord || 'this source says it is not there';
  } else {
    // THE CLASS COMES FROM A FIXED MAP, not from the value. The look row's value is an appearance
    // NAME, so building a class out of it made the stylesheet take a hook from server data — an
    // appearance that happened to sanitise to an existing class name would pick up its styling.
    const v = String(c.v);
    s.className = 'eq-cell has' + (KNOWN_VALUE_CLASS[v] ? ' ' + KNOWN_VALUE_CLASS[v] : '');
    s.textContent = v;
  }
  return s;
}

// The three source lights, said once at the top. Three unknown columns and a broken join look
// identical in the table alone, and they want completely different reactions.
function equipSources(host, sources) {
  const bar = document.createElement('div');
  bar.className = 'eq-sources';
  for (const key of ['cold', 'filed', 'live']) {
    const s = (sources && sources[key]) || {};
    bar.append(equipChip(key, s.known === true, s.why));
  }
  host.append(bar);
}

// One light. Shared with the carried section, which lights a different pair of sources — two
// builders would let the two halves of one pane disagree about what an unlit chip means.
function equipChip(key, known, why) {
  const chip = document.createElement('span');
  chip.className = 'eq-src ' + (known ? 'on' : 'off');
  chip.textContent = key + (known ? '' : ' ?');
  // WHY, not just that it is off. "no body" and "the archive read failed" are the same grey chip
  // and want opposite reactions — walk over to her, or fix the filed name.
  chip.title = known ? 'this source answered' : (why || 'this source did not answer');
  return chip;
}

// STILL WORKING, said in words and not left to be inferred from a row of question marks. The archive
// read is asynchronous and shares one slot with the in-game Probes tab, so "not yet" is a normal
// state that can last several polls -- and a pane full of "?" with no explanation reads as a broken
// panel rather than a busy one.
//
// It quotes the SOURCE'S OWN reason where there is one ("reading the archives", "the single slot is
// taken"), because the two look identical from here and want different patience.
//
// Names whichever source is pending: `pending` is set by the archive read OR the record read.
function equipLoading(host, r) {
  const sources = (r && r.sources) || {};
  const carried = (r && r.carried) || {};
  const why = [];
  if (!(sources.cold && sources.cold.known === true)) why.push(sources.cold && sources.cold.why);
  if (carried.known === false) why.push(carried.why);
  const t = document.createElement('div');
  t.className = 'vo-loading';
  t.textContent = (why.filter(Boolean).join(' · ') || 'reading the archives') + '…';
  host.append(t);
}

// A reading + the fix it wants, as one line. `fix` empty is itself a finding: a mod or a quest
// changed her, and that is not ours to undo.
function equipVerdict(host, v, bad) {
  const wrap = document.createElement('div');
  wrap.className = 'eq-verdict' + (bad ? ' bad' : '');
  const r = document.createElement('span');
  r.className = 'rd';
  r.textContent = v.reading || '';
  wrap.append(r);
  if (v.fix) {
    const f = document.createElement('span');
    f.className = 'fx';
    f.textContent = '→ ' + v.fix;
    wrap.append(f);
  }
  if (v.basis) {
    const b = document.createElement('span');
    b.className = 'bs';
    b.textContent = v.basis;
    b.title = 'the sources this reading was drawn from';
    wrap.append(b);
  }
  host.append(wrap);
  return wrap;
}

// WHETHER A ROW IS A FAULT IS THE SERVER'S CALL. This file used to keep its own list of quiet
// patterns beside the one OutfitApi.cpp counts `disagree` from -- they agreed, which holds right up
// until a pattern is added to one of them and the header says two problems while one row is amber.
const isFault = (v) => (v && v.fault) === true;

export function renderEquipPane(r) {
  const host = $('npc-equip');
  if (!host) return;
  host.textContent = '';

  if (!r || r.ok === false) {
    renderEquipFailure((r && r.error) || 'the mod refused the request');
    return;
  }

  equipSources(host, r.sources);
  if (r.pending === true) equipLoading(host, r);

  // IS ANY OF THIS DURABLE. Read before the clothes, because a plan filed against an unpromoted row
  // silently does nothing -- and that used to be discovered a save later.
  const row = r.row || {};
  const rowWrap = document.createElement('div');
  rowWrap.append(h3('durability'));
  equipVerdict(rowWrap, row, isFault(row));
  host.append(rowWrap);

  // THE LOOK AS A WHOLE, read next: a mismatch here explains every component row at once, because
  // component names belong to a recipe and a body built from another one makes the table a list of
  // strangers rather than a list of faults.
  const look = r.look || {};
  const lookWrap = document.createElement('div');
  lookWrap.append(h3('the look'));
  const lookRow = document.createElement('div');
  lookRow.className = 'eq-look';
  // ONE ABSENT-WORD PER COLUMN. Passing "nothing is filed" to all three put a claim about the FILED
  // source into the tooltip of an absent COLD cell — the right glyph explaining the wrong source.
  const LOOK_ABSENT = { cold: 'the archives name no default look',
                        filed: 'nothing is filed',
                        live: 'no body is wearing one' };
  for (const which of ['cold', 'filed', 'live']) {
    const cellWrap = document.createElement('span');
    cellWrap.className = 'eq-lookcell';
    const b = document.createElement('b'); b.textContent = which;
    cellWrap.append(b, equipCell(look[which], LOOK_ABSENT[which]));
    lookRow.append(cellWrap);
  }
  lookWrap.append(lookRow);
  equipVerdict(lookWrap, look, isFault(look));
  // The hide's SCOPE, when it is wrong: SetBodyState refuses a body built as anything else,
  // permanently, and nothing logs that today.
  if (look.scope) {
    equipVerdict(lookWrap, { reading: look.scope }, true);
  }
  // BROWSE ANY LOOK THE TEMPLATE OFFERS. Panam ships 75; a row of 75 chips is not a way to find one.
  // A datalist is the native searchable combo -- type to filter, no library, and it degrades to a
  // plain text box in anything that does not support it.
  if (Array.isArray(look.offers) && look.offers.length) {
    const wrap = document.createElement('div');
    wrap.className = 'eq-pick';
    const lab = document.createElement('b');
    lab.textContent = 'show look';
    const box = document.createElement('input');
    box.type = 'search';
    box.className = 'eq-look-pick';
    box.setAttribute('list', 'eq-offers');
    box.placeholder = look.offers.length + ' to choose from…';
    box.value = look.browsing ? (look.showing || '') : '';
    const list = document.createElement('datalist');
    list.id = 'eq-offers';
    for (const a of look.offers) {
      const o = document.createElement('option');
      o.value = a;
      list.append(o);
    }
    // ONLY ON A REAL CHOICE. `change` fires when the field is committed, not on every keystroke --
    // each one would start an archive read, and that read is a single slot shared with the in-game
    // Probes tab.
    box.onchange = () => {
      const want = String(box.value || '').trim();
      equipShowing = (want && look.offers.indexOf(want) >= 0) ? want : '';
      if (N.selected) pollEquip(N.selected, equipGen);
    };
    wrap.append(lab, box, list);

    if (look.browsing) {
      // SAY WHICH QUESTION IS BEING ANSWERED. The filed and live columns are about the look she is
      // built as, so against another look's components they mean nothing -- the server has already
      // dropped the verdicts, and this says why the pane went quiet.
      const note = document.createElement('div');
      note.className = 'eq-verdict';
      const t = document.createElement('span');
      t.className = 'rd';
      t.textContent = 'browsing "' + (look.showing || '') + '" — what this look CONSISTS of. ' +
                      'Filed and live are about the look she is built as, so they are not compared here.';
      const back = document.createElement('button');
      back.className = 'vbtn';
      back.textContent = 'back to the filed look';
      back.onclick = () => { equipShowing = ''; box.value = ''; if (N.selected) pollEquip(N.selected, equipGen); };
      note.append(t, back);
      wrap.append(note);
    }
    lookWrap.append(wrap);
  }
  host.append(lookWrap);

  // WHAT THEY WEAR, then WHAT THEY CARRY. Two reads, two sets of sources, one pane -- and they are
  // rendered as two sections rather than one list of things-on-a-person, because a mesh component
  // and a weapon disagree with completely different things.
  equipComponents(host, r);
  equipCarried(host, r.carried);
  equipKit(host, r.kit);
}

// THE KIT READ'S OWN ANSWER (npc-kit.md §4.7): the combat rank's three legs, and what is FILED for them --
// weapon rows and goods out of npc_items. Arrives with the first live read, body or none.
function equipKit(host, k) {
  if (!k || typeof k !== 'object' || !Object.keys(k).length) return;
  const wrap = document.createElement('div');

  const rk = (k.rank && typeof k.rank === 'object') ? k.rank : null;
  if (rk) {
    wrap.append(h3('combat rank'));
    const row = document.createElement('div');
    row.className = 'eq-look';
    const rec = rk.record || {};
    const body = rk.body || {};
    const want = rk.rank ? rk.rank + (rk.style ? ' · ' + rk.style : '') : '';
    const recV = rec.archetype || rec.rarity ? [rec.archetype, rec.rarity].filter(Boolean).join(' · ') : '';
    const bodyV = Array.isArray(body.stats) ? body.stats.join(', ') : '';
    const CELLS = [['filed', { v: want, known: rk.wantKnown === true }, 'no rank is filed'],
                   ['record', { v: recV, known: rec.known === true }, 'the record names no archetype'],
                   // ABSENT IS AN ANSWER: present:false is "no body", not "could not ask" (it arrives known:false).
                   ['body', { v: bodyV, known: body.known === true || body.present === false },
                    body.present ? 'no archetype flag is on' : 'no body']];
    for (const [label, cell, absent] of CELLS) {
      const cw = document.createElement('span');
      cw.className = 'eq-lookcell';
      const b = document.createElement('b'); b.textContent = label;
      cw.append(b, equipCell(cell, absent));
      row.append(cw);
    }
    wrap.append(row);
    const RANK_READING = { none: 'nothing filed, nothing staged', agree: 'filed, on the record and on the body',
                           respawn: 'on the record; the body takes it when it is rebuilt',
                           restage: 'the record does not carry what is chosen -- re-staged at the next spawn',
                           cold: 'filed; there is no body to check it against', unknown: 'could not be read' };
    equipVerdict(wrap, { reading: (RANK_READING[rk.verdict] || rk.verdict || '') + (rk.why ? ' — ' + rk.why : '') },
                 rk.verdict === 'restage' || rk.verdict === 'unknown');
  }

  // FILED, not granted: what WE put on them, which the record table above cannot show.
  const filed = Array.isArray(k.filed) ? k.filed : [];
  const goods = Array.isArray(k.goods) ? k.goods : [];
  wrap.append(h3('filed for them (' + (filed.length + goods.length) + ')'));
  if (!filed.length && !goods.length) {
    const t = document.createElement('div');
    t.className = 'txt dim';
    t.textContent = k.rowsRead === false ? 'Nothing read — ' + (k.why || 'the memory store is not up') + '.'
                                         : 'No weapon or goods row is filed for them.';
    wrap.append(t);
  } else {
    const meta = document.createElement('div');
    meta.className = 'meta';
    for (const f of filed) kv(meta, f.slot, (f.item || '') + (f.landed && f.landed !== f.item ? ' → ' + f.landed : ''));
    for (const g of goods) kv(meta, 'goods', (g.item || '') + ' ×' + (g.qty === undefined ? 1 : g.qty));
    wrap.append(meta);
  }
  if (k.armed) {
    const t = document.createElement('div');
    t.className = 'txt dim';
    t.textContent = 'the prompt reads: ' + k.armed;
    wrap.append(t);
  }
  host.append(wrap);
}

// ONE ROW PER COMPONENT, joined on the component name.
function equipComponents(host, r) {
  const parts = Array.isArray(r.parts) ? r.parts : [];
  const counts = r.counts || {};
  const tblWrap = document.createElement('div');
  tblWrap.append(h3('components (' + (counts.parts === undefined ? parts.length : counts.parts) + ')'));

  const meta = document.createElement('div');
  meta.className = 'meta';
  kv(meta, 'disagree', counts.disagree === undefined ? '?' : counts.disagree);
  if (typeof r.ageMs === 'number' && r.ageMs >= 0) {
    // STALENESS IS PART OF THE DATA. A reading from before the last load screen must not draw
    // identically to one from this second.
    kv(meta, 'read', (r.ageMs / 1000).toFixed(1) + 's ago');
  }
  tblWrap.append(meta);

  if (!parts.length) {
    const t = document.createElement('div');
    t.className = 'txt dim';
    // NOT "she is wearing nothing". No source claimed a component, which with the game shut is the
    // expected answer and says nothing about what she has on.
    // Same rule: when cold could not be asked, say why rather than "nobody named one".
    const coldWhy = (r.sources && r.sources.cold && r.sources.cold.known !== true &&
                     r.sources.cold.why) || '';
    t.textContent = r.pending ? 'Still reading — the components will appear here.'
                  : coldWhy   ? 'No components read — ' + coldWhy + '.'
                              : 'No source named a component for this character.';
    tblWrap.append(t);
    host.append(tblWrap);
    return;
  }

  const tbl = document.createElement('div');
  tbl.className = 'eq-table';
  const head = document.createElement('div');
  head.className = 'eq-row head';
  for (const label of ['component', 'cold', 'filed', 'live', 'reading']) {
    const c = document.createElement('span');
    c.className = label === 'component' ? 'eq-name' : label === 'reading' ? 'eq-read' : 'eq-cell';
    c.textContent = label;
    head.append(c);
  }
  tbl.append(head);

  // GROUPED, and the server has already ordered them — chrome first, then head to feet, then the
  // ones the grammar could not place. A heading goes in whenever the group changes, so the reader
  // sees "cyberware / torso / legs" rather than 28 mesh names in a column.
  let lastGroup = null;
  for (const p of parts) {
    const group = p.group || 'other';
    if (group !== lastGroup) {
      lastGroup = group;
      const h = document.createElement('div');
      h.className = 'eq-row group';
      const label = document.createElement('span');
      label.className = 'eq-name';
      // `other` is not a category, it is an admission — the grammar could not place this component.
      // Naming it that way keeps it from reading as a real group of clothing.
      label.textContent = group === 'other' ? 'unplaceable' : group;
      const n = document.createElement('span');
      n.className = 'eq-read';
      const count = parts.filter((q) => (q.group || 'other') === group).length;
      n.textContent = count + (count === 1 ? ' component' : ' components');
      h.append(label, n);
      tbl.append(h);
    }

    const line = document.createElement('div');
    line.className = 'eq-row' + (isFault(p) ? ' bad' : '');

    const nm = document.createElement('span');
    nm.className = 'eq-name';
    nm.textContent = p.name || '';
    // The garment noun the grammar parsed, when there is one -- "jacket" is what a person reads a
    // row by, and the component name is what the code joins on. Both, not one.
    if (p.word) nm.title = p.word + (p.region ? ' (' + p.region + ')' : '');
    line.append(nm);

    line.append(equipCell(p.cold, 'not part of this look'),
                equipCell(p.filed, 'nothing filed for it'),
                equipCell(p.live, 'not on the body'));

    const rd = document.createElement('span');
    rd.className = 'eq-read';
    rd.textContent = p.reading || '';
    if (p.fix) rd.title = 'fix: ' + p.fix;
    line.append(rd);
    tbl.append(line);
  }
  tblWrap.append(tbl);
  host.append(tblWrap);
}

// ---- what they CARRY ----------------------------------------------------------------------------
// THE OTHER HALF OF "EQUIPMENT", and a different read: clothes come off the archives, weapons off the
// Character record's flats. The two fail separately -- a depot timeout leaves the components unread
// while the grant reads fine -- so this section carries its OWN source chips rather than borrowing
// the ones at the top of the pane.
//
// GRANTED IS NOT HELD. Flats are read at spawn and an idle NPC keeps the weapon stowed, so nothing
// here says a gun is in a hand; the server says that in one sentence and it is rendered, not
// respelled.
//
// TWO COLUMNS, NOT THREE: the record's grant against the body. What WE filed for them is its own
// section below (equipKit), since a filed row is not a grant.
function equipCarried(host, c) {
  const wrap = document.createElement('div');
  const counts = (c && c.counts) || {};
  // `?`, NOT 0, FOR A SOURCE THAT DID NOT ANSWER. A count is a claim, and "carried (0)" over an
  // unread record is the same claim the cells below it are built to avoid making.
  const known = !!c && c.known === true;
  wrap.append(h3('carried (' + (known ? (counts.items === undefined ? 0 : counts.items) : '?') + ')'));

  // A PANEL AND A DLL THAT SKEW BY A VERSION. No `carried` block is "this build cannot answer",
  // which is not the same as "they carry nothing" -- the forbidden direction, one level up.
  if (!c || typeof c !== 'object') {
    const t = document.createElement('div');
    t.className = 'txt dim';
    t.textContent = 'This mod build does not answer what a character carries.';
    wrap.append(t);
    host.append(wrap);
    return;
  }

  const bar = document.createElement('div');
  bar.className = 'eq-sources';
  bar.append(equipChip('record', c.known === true, c.why));
  const live = (c.live && typeof c.live === 'object') ? c.live : {};
  bar.append(equipChip('live', live.known === true, live.why));
  wrap.append(bar);

  // WHAT THE RECORD SAYS ABOUT THEM, as cells: an empty archetype on a record we READ is an answer
  // ("this one names none"), and on a record we could not read it is nothing at all.
  const facts = document.createElement('div');
  facts.className = 'eq-look';
  const FACTS = [['archetype', c.archetype, 'the record names no archetype'],
                 ['body', c.bodyClass, 'the record names no body class'],
                 ['rarity', c.rarity, 'the record names no rarity'],
                 ['armed', c.armed, 'the record grants nothing']];
  for (const [label, cell, absent] of FACTS) {
    const cellWrap = document.createElement('span');
    cellWrap.className = 'eq-lookcell';
    const b = document.createElement('b'); b.textContent = label;
    cellWrap.append(b, equipCell(cell, absent));
    facts.append(cellWrap);
  }
  wrap.append(facts);
  equipVerdict(wrap, c, isFault(c));
  equipArchetype(wrap, c);

  if (c.record || counts.faults !== undefined) {
    const meta = document.createElement('div');
    meta.className = 'meta';
    // WHICH RECORD THIS IS ABOUT. A promoted crowd body's npcId says nothing about what it spawns as,
    // so the grant below is only as right as this line.
    if (c.record) kv(meta, 'record', c.record);
    // Only when the NAME is missing: it is what separates "no archetype" from "the type hop broke".
    if (c.archetypeRef && !(c.archetype && c.archetype.v)) {
      kv(meta, 'archetype ref', c.archetypeRef).title =
        'the record names an archetype, but its type would not resolve to a name';
    }
    // NOT GATED ON THE RECORD BEING NAMED: the fault count used to disappear along with it.
    if (counts.faults !== undefined) kv(meta, 'faults', counts.faults);
    if (c.inHand) kv(meta, 'in hand', c.inHand);
    wrap.append(meta);
  }

  const items = Array.isArray(c.items) ? c.items : [];
  const groups = Array.isArray(c.groups) ? c.groups : [];
  if (!items.length && !groups.length) {
    const t = document.createElement('div');
    t.className = 'txt dim';
    // The SOURCE'S own reason, never a guess at one: "no record to read" and "reading the record"
    // are both known:false, and calling the first one "still reading" waits for ever in words.
    t.textContent = c.known === true
      ? 'This record grants no equipment.'
      : 'Nothing read — ' + (c.why || 'the record could not be asked') + '.';
    wrap.append(t);
    host.append(wrap);
    return;
  }

  const tbl = document.createElement('div');
  tbl.className = 'eq-table';
  const head = document.createElement('div');
  head.className = 'eq-row pair head';
  for (const label of ['item', 'record', 'live', 'reading']) {
    const cell = document.createElement('span');
    cell.className = label === 'item' ? 'eq-name' : label === 'reading' ? 'eq-read' : 'eq-cell';
    cell.textContent = label;
    head.append(cell);
  }
  tbl.append(head);

  const drawn = new Set();
  for (const g of groups) {
    // THE HEADING CARRIES THE GROUP'S OWN VERDICT, because a group that grants nothing has no item
    // row to be amber -- at n=0 "names no group" and "names a group with no items" are the same
    // empty list, and only the second is broken.
    const h = document.createElement('div');
    h.className = 'eq-row group' + (isFault(g) ? ' bad' : '');
    const label = document.createElement('span');
    label.className = 'eq-name';
    // The name when the debug table had one, the packed id when it did not.
    label.textContent = g.key + (g.name ? ' · ' + g.name : g.id ? ' · ' + g.id : '');
    if (g.name && g.id) label.title = 'id ' + g.id;
    const rd = document.createElement('span');
    rd.className = 'eq-read';
    rd.textContent = g.reading || '';
    if (g.fix) rd.title = 'fix: ' + g.fix;
    h.append(label, rd);
    tbl.append(h);
    for (const it of items) {
      if (it.group !== g.key) continue;
      drawn.add(it);
      tbl.append(equipItemRow(it));
    }
  }
  // ANYTHING THE RECORD DID NOT GRANT still gets a row -- a gun a quest handed them is not a fault,
  // but it is not nothing either, and dropping it would make the table a list of expectations rather
  // than a list of facts.
  const rest = items.filter((it) => !drawn.has(it));
  if (rest.length) {
    const h = document.createElement('div');
    h.className = 'eq-row group';
    const label = document.createElement('span');
    label.className = 'eq-name';
    label.textContent = 'not granted by the record';
    const n = document.createElement('span');
    n.className = 'eq-read';
    n.textContent = rest.length + (rest.length === 1 ? ' item' : ' items');
    h.append(label, n);
    tbl.append(h);
    for (const it of rest) tbl.append(equipItemRow(it));
  }
  wrap.append(tbl);

  // SAID ONCE, UNDER THE TABLE. A TweakDBID is a one-way CRC32 and TweakDB keeps no names, so the
  // DLL can only hand back the packed id -- the game's debug string table can name one and only
  // script can reach it. A number with no explanation reads as a bug in this pane.
  // Only when a row actually shows a number: the reader names most ids now, and a standing note
  // about hashes over a table of names is noise.
  // ANY bare number on screen, not just an item row: a record with no items still shows its
  // group heading, and an unexplained number there reads as a bug in this pane.
  const bareNumber = items.some((it) => !it.name)
    || (Array.isArray(c.groups) && c.groups.some((g) => g && !g.name && g.id));
  if (bareNumber) {
    const foot = document.createElement('div');
    foot.className = 'txt dim';
    // TWO REASONS FOR A NUMBER, and they want opposite reactions: this build cannot name anything,
    // or this one id is not in the table.
    foot.textContent = c.namesResolve === false
      ? 'Ids show as numbers: the name lookup is unavailable in this build.'
      : 'Rows showing a number are ids the game’s debug name table did not know.';
    wrap.append(foot);
  }
  // The server's own sentence, on its own line: two claims run together read as one.
  if (c.note) {
    const note = document.createElement('div');
    note.className = 'txt dim';
    note.textContent = c.note;
    wrap.append(note);
  }
  host.append(wrap);
}

// WHAT THE ARCHETYPE DOES. A name is not an answer -- TechieT3 grants no weapon at all, only stats
// and abilities, so a pane showing "archetype TechieT3, unarmed" reads as a broken record.
function equipArchetype(host, c) {
  const d = (c.detail && typeof c.detail === 'object') ? c.detail : {};
  const stats = Array.isArray(d.stats) ? d.stats : [];
  const abilities = Array.isArray(d.abilities) ? d.abilities : [];
  const patterns = Array.isArray(d.patterns) ? d.patterns : [];
  if (!stats.length && !abilities.length && !patterns.length) {
    // An archetype that resolved but grants nothing is a finding; one that never resolved is not.
    if (c.known === true && c.archetype && c.archetype.v) {
      const t = document.createElement('div');
      t.className = 'txt dim';
      t.textContent = 'This archetype moves no stat and grants no ability.';
      host.append(t);
    }
    return;
  }

  host.append(h3('what the archetype does'));
  const tbl = document.createElement('div');
  tbl.className = 'eq-table';
  const head = document.createElement('div');
  head.className = 'eq-row pair head';
  for (const label of ['stat', 'modifier', 'value', '']) {
    const cell = document.createElement('span');
    cell.className = label === 'stat' ? 'eq-name' : label === '' ? 'eq-read' : 'eq-cell';
    cell.textContent = label;
    head.append(cell);
  }
  tbl.append(head);

  for (const s of stats) {
    const line = document.createElement('div');
    line.className = 'eq-row pair';
    const nm = document.createElement('span');
    nm.className = 'eq-name';
    nm.textContent = s.stat || '';
    // `named:false` means the id would not resolve -- the row is real, the WORD for it is missing.
    if (s.named === false) { nm.classList.add('dim'); nm.title = 'the stat id would not resolve to a name'; }
    const mod = document.createElement('span');
    mod.className = 'eq-cell has';
    mod.textContent = s.modifier || '';
    const val = document.createElement('span');
    val.className = 'eq-cell has';
    val.textContent = s.value || '';
    const pad = document.createElement('span');
    pad.className = 'eq-read';
    line.append(nm, mod, val, pad);
    tbl.append(line);
  }
  host.append(tbl);

  // {id,name} or a bare id, depending on whether the debug table knew it.
  const readable = (e) => (e && typeof e === 'object') ? (e.name || e.id || '') : String(e || '');
  for (const [label, ids] of [['abilities', abilities], ['shooting patterns', patterns]]) {
    if (!ids.length) continue;
    const meta = document.createElement('div');
    meta.className = 'meta';
    kv(meta, label, ids.map(readable).filter(Boolean).join(', '));
    host.append(meta);
  }
}

function equipItemRow(it) {
  const line = document.createElement('div');
  line.className = 'eq-row pair' + (isFault(it) ? ' bad' : '');
  const nm = document.createElement('span');
  nm.className = 'eq-name';
  // A NAME IF ANY SOURCE COULD GIVE ONE, and the id when none could. The record read cannot name an
  // item at all (TweakDB keeps hashes), so on the cold-only path this is always the number.
  nm.textContent = it.name || it.id || '';
  const where = [it.name ? 'id ' + it.id : '', it.slot ? 'in slot ' + it.slot : ''].filter(Boolean);
  if (where.length) nm.title = where.join(' · ');
  line.append(nm,
              equipCell(it.cold, 'the record does not grant it'),
              equipCell(it.live, 'not on the body'));
  const rd = document.createElement('span');
  rd.className = 'eq-read';
  rd.textContent = it.reading || '';
  if (it.fix) rd.title = 'fix: ' + it.fix;
  line.append(rd);
  return line;
}
