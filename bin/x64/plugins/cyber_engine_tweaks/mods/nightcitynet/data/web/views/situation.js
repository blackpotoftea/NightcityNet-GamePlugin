// situation.js — a promoted NPC's class, home and workplace: where they live, and when that changed.
//
// Design: docs/design/npc-situation-editing.md.
//
// WHY THIS IS STILL ITS OWN TAB. The NPCs tab now LISTS this roster alongside the cast — it is the
// list of everybody, and a promoted crowd body that appeared nowhere in it was a person the panel
// could not reach. What it does not do is EDIT anybody's situation, and that is this tab: the two
// stores stay separate (a crowd body has no file in data/characters/; a sheet is not a persisted
// row), so listing them together must never become writing to them together — the conflation
// NpcApi.h warns about is about the QUESTION each store answers, not about which page shows it.
//
// THE ONE THING THIS UI MUST GET RIGHT is the move/correction choice. A wrong draw and a life event
// look identical here — one address replacing another — and mean the opposite: a move keeps history
// and writes her a memory, a correction keeps nothing because it was never true. So the two are
// SEPARATE BUTTONS with the consequence written on them, never a dropdown defaulting to one.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';

export const MARKUP = `
    <div class="card side npc-list">
      <div class="card-head">
        <span>PROMOTED</span><span class="right" id="sit-count">0</span>
      </div>
      <input id="sit-filter" type="search" placeholder="filter…" autocomplete="off">
      <div class="near" id="sit-rows"></div>
    </div>
    <div class="card grow npc-detail">
      <div class="card-head"><span id="sit-title">SELECT SOMEONE</span>
        <span class="right" id="sit-src"></span></div>
      <div class="npc-body" id="sit-body">
        <p class="empty">Everyone V has kept or talked to, from <code>persisted_npcs</code>. Their
          class decides which half of the city they can afford, so changing it is what moves
          somebody — and a move is remembered, by us and by them.</p>
      </div>
    </div>`;

export function wire() {
  $('sit-filter').oninput = (e) => { S.filter = e.target.value; renderList(); };
}

export const S = { list: null, filter: '', selected: null, cur: null, choices: null, busy: false };

const TIERS = ['rich', 'normal', 'poor', 'lawless'];

export async function loadSituations() {
  let r;
  // An empty roster and a failed fetch must not look identical.
  try {
    r = await getJSON('api/situations');
  } catch (e) {
    const host = $('sit-rows');
    if (host) {
      host.textContent = '';
      const t = document.createElement('div');
      t.className = 'txt';
      t.textContent = 'Could not read the situations: ' + String((e && e.message) || e);
      host.append(t);
    }
    return;
  }
  S.list = (r && r.ok) ? r.npcs : [];
  renderList();
}

// ---------------------------------------------------------------------------

function renderList() {
  const host = $('sit-rows');
  if (!host || !S.list) return;
  const q = S.filter.trim().toLowerCase();
  const rows = S.list.filter(n =>
    !q || (n.name || '').toLowerCase().includes(q) || (n.npcId || '').toLowerCase().includes(q));
  $('sit-count').textContent = String(rows.length);
  host.textContent = '';

  for (const n of rows) {
    const el = document.createElement('div');
    el.className = 'npc-row' + (S.selected === n.npcId ? ' on' : '');
    el.onclick = () => select(n.npcId);

    // THE TIER IS THE SIGNAL, so it is the thing with the colour. Somebody with NO tier has never
    // been drawn a home at all, and they are exactly who this tab is for -- dimmed, never hidden.
    const dot = document.createElement('span');
    dot.className = 'tier ' + (n.tier || 'none');
    dot.title = n.tier || 'no class read';

    const nm = document.createElement('span');
    nm.className = 'nm';
    nm.textContent = n.name || n.npcId;

    const meta = document.createElement('span');
    meta.className = 'meta';
    meta.textContent = n.homeProse || 'no home';

    el.append(dot, nm, meta);
    // CARRIED means V chose to keep them with V, which is stronger than merely having a sheet.
    if (n.carried) { const p = document.createElement('span'); p.className = 'chip'; p.textContent = 'kept'; el.append(p); }
    // A LIFE WITH A SHAPE. Somebody who has moved twice is a different proposition from somebody who
    // never has, and it is the one thing worth seeing without opening them.
    if (n.moves > 0) {
      const m = document.createElement('span');
      m.className = 'chip moved';
      m.textContent = n.moves + '× moved';
      el.append(m);
    }
    host.append(el);
  }
  if (!rows.length) {
    const p = document.createElement('p');
    p.className = 'empty';
    p.textContent = S.list.length ? 'Nothing matches that filter.'
                                  : 'Nobody kept yet. Promote a crowd NPC in game and they appear here.';
    host.append(p);
  }
}

async function select(npcId) {
  S.selected = npcId;
  renderList();
  try {
    S.cur = await getJSON('api/situation?id=' + encodeURIComponent(npcId));
  } catch (e) {
    // Otherwise the row highlights and the PREVIOUS character's situation stays on screen under it.
    if (S.selected !== npcId) return;
    S.cur = { ok: false, error: String((e && e.message) || e) };
    renderDetail();
    return;
  }
  if (!S.choices) {
    try { S.choices = await getJSON('api/situation/choices'); } catch { S.choices = null; }
  }
  renderDetail();
}

// ---------------------------------------------------------------------------

function line(label, value, src) {
  const row = document.createElement('div');
  row.className = 'sit-kv';
  const k = document.createElement('span'); k.className = 'sit-k'; k.textContent = label;
  const v = document.createElement('span'); v.textContent = value || '—';
  if (!value) v.className = 'dim';
  row.append(k, v);
  // WHERE IT CAME FROM, always shown. The difference between an address we drew, one we watched and
  // one a human set is the difference between a guess and a fact, and a panel that hides it cannot
  // tell a working feature from a silent one.
  if (src) { const s = document.createElement('i'); s.textContent = src; row.append(s); }
  return row;
}

function renderDetail() {
  const body = $('sit-body');
  const c = S.cur;
  if (!body) return;
  body.textContent = '';
  if (!c || !c.ok) {
    const p = document.createElement('p'); p.className = 'empty';
    p.textContent = (c && c.error) || 'No stored sheet for this one.';
    body.append(p);
    return;
  }

  $('sit-title').textContent = (c.name || c.npcId).toUpperCase();
  $('sit-src').textContent = c.npcId;

  body.append(line('class', c.tier, c.tierSrc));
  body.append(line('home', c.home && c.home.prose, c.home && c.home.src));
  body.append(line('work',
                   c.work && (c.work.cleared ? 'none — cleared' : c.work.prose),
                   c.work && c.work.src));

  // WHERE SHE USED TO LIVE. On the panel and NEVER in a prompt -- rendered there, every NPC who ever
  // moved would open by announcing their property history. She knows because it is in her MEMORY,
  // which is retrieved when relevant.
  const was = (c.home && c.home.was) || [];
  if (was.length) {
    const h = document.createElement('p'); h.className = 'sit-head'; h.textContent = 'before that';
    body.append(h);
    for (const w of was) {
      const r = document.createElement('div'); r.className = 'sit-kv was';
      const k = document.createElement('span'); k.className = 'k'; k.textContent = w.tier || '';
      const v = document.createElement('span'); v.textContent = w.prose || w.district || '';
      r.append(k, v);
      body.append(r);
    }
  }

  if (!c.editable) {
    const p = document.createElement('p');
    p.className = 'empty';
    p.textContent = 'This is an authored character — their situation is written in ' +
                    'data/characters/, not here. Editing it would show a change the game ignores.';
    body.append(p);
    return;
  }
  body.append(editor(c));
}

// ---------------------------------------------------------------------------
// THE EDITOR. Pick what to change, then say WHICH KIND of change it is -- the two buttons are the
// point of the whole screen.
function editor(c) {
  const wrap = document.createElement('div');
  wrap.className = 'sit-edit';

  const tierSel = document.createElement('select');
  tierSel.append(new Option('— class unchanged —', ''));
  for (const t of TIERS) tierSel.append(new Option(t, t, false, false));
  wrap.append(field('class', tierSel,
    'Class decides which districts they can afford. Changing it is what moves somebody.'));

  const districts = (S.choices && S.choices.districts) || [];
  const distSel = document.createElement('select');
  distSel.append(new Option('— home unchanged —', ''));
  for (const d of districts) {
    // A DISTRICT WITH NO CORNERS is offered and labelled, not hidden: West Wind Estate and the
    // Badlands genuinely have none, and an empty picker there is the truth about the place.
    distSel.append(new Option(`${d.name} (${d.tier})` + (d.hasPlaces ? '' : ' — no corners'),
                              d.name));
  }
  const placeSel = document.createElement('select');
  placeSel.append(new Option('— anywhere in it —', ''));
  distSel.onchange = async () => {
    placeSel.textContent = '';
    placeSel.append(new Option('— anywhere in it —', ''));
    if (!distSel.value) return;
    let r;
    try {
      r = await getJSON('api/situation/choices?district=' + encodeURIComponent(distSel.value));
    } catch (e) {
      // A dropdown that silently stays empty reads as "this district has no places".
      placeSel.append(new Option('— could not load places —', ''));
      return;
    }
    const p = r && r.places;
    if (!p || !p.ok) return;
    for (const x of p.crossings) placeSel.append(new Option(x, x));
    for (const x of p.streets)   placeSel.append(new Option('off ' + x, x));
  };
  wrap.append(field('home', distSel, 'District, then a corner in it — or leave the corner blank.'));
  wrap.append(field('', placeSel, ''));

  const clearWork = document.createElement('input');
  clearWork.type = 'checkbox';
  wrap.append(field('clear work', clearWork,
    'Marks them as having no job. Distinct from having none recorded — that fills itself in again.'));

  const msg = document.createElement('p');
  msg.className = 'empty';

  const buttons = document.createElement('div');
  buttons.className = 'sit-actions';

  const mk = (label, kind, hint) => {
    const b = document.createElement('button');
    b.textContent = label;
    b.title = hint;
    b.onclick = () => apply(c.npcId, kind, tierSel, distSel, placeSel, clearWork, msg);
    return b;
  };
  // TWO BUTTONS, NOT A DROPDOWN. The consequence is on the label, because this is the one choice
  // the data cannot make for you and getting it wrong either invents a biography or throws one away.
  buttons.append(mk('They moved', 'move',
                    'It WAS true and now is not. Keeps the old address as history, and writes them '
                    + 'a memory of moving.'));
  buttons.append(mk('Fix a mistake', 'correction',
                    'It was never true. Keeps no history and writes no memory — there is nothing '
                    + 'for them to remember.'));
  wrap.append(buttons, msg);
  return wrap;
}

function field(label, control, hint) {
  const row = document.createElement('div');
  row.className = 'sit-kv';
  const k = document.createElement('span'); k.className = 'sit-k'; k.textContent = label;
  row.append(k, control);
  if (hint) { const i = document.createElement('i'); i.textContent = hint; row.append(i); }
  return row;
}

async function apply(npcId, kind, tierSel, distSel, placeSel, clearWork, msg) {
  if (S.busy) return;
  const body = { kind };
  if (tierSel.value) body.tier = tierSel.value;
  if (distSel.value) body.home = { district: distSel.value, name: placeSel.value || '' };
  if (clearWork.checked) body.work = null;

  if (!body.tier && !body.home && !('work' in body)) {
    msg.textContent = 'Nothing selected to change.';
    return;
  }
  S.busy = true;
  msg.textContent = 'applying…';
  let r;
  try { r = await postJSON('api/situation?id=' + encodeURIComponent(npcId), body); }
  catch (e) { S.busy = false; msg.textContent = 'request failed: ' + e; return; }
  S.busy = false;

  if (!r || !r.ok) {
    // THE REASON, VERBATIM. The API refuses for real reasons -- an authored character, a corner that
    // is not in that district -- and paraphrasing them here would lose the one useful part.
    msg.textContent = (r && r.error) || 'refused';
    return;
  }
  S.cur = r;
  await loadSituations();          // the list carries tier/home/moves, so it is stale now
  renderDetail();
}
