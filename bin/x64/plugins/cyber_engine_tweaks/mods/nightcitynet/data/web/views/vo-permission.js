// vo-permission.js — "do you have permission to use the game's own voice lines": a strip under the title
// bar while it is unanswered, and the same two buttons on the Voices tab. The answer goes through the
// guarded route the setup's Settings page uses. docs/design/vo-permission.md §5.
'use strict';

import { $ } from '../core/dom.js';
import { postJSON } from '../core/api.js';
import { S } from '../core/store.js';

const QUESTION = "Do you have permission to use the game's own voice lines?";
const WHY = "Yes sends a few short clips of each character's lines from the game to your voice service, which "
          + 'makes that character a voice of their own, and V too. No gives everyone, V included, the voice '
          + "service's stock voices, and nothing is cloned.";

// Answered here and not yet in /api/status: the host rebuild that applies it reports a beat later.
let answered = null;
let note = '';

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
}

// The answer as the DLL reports it: '' (not asked), 'yes', 'no', or undefined from a DLL without it.
export function currentAnswer(status) {
  const h = (status && status.host) || {};
  const live = typeof h.voPermission === 'string' ? h.voPermission : undefined;
  if (answered !== null && live === answered) answered = null;
  return answered !== null ? answered : live;
}

// An answer the setup's Settings page saved, so the strip and the card do not show the old one a beat.
export function noteVoPermission(permitted) {
  answered = permitted ? 'yes' : 'no';
  note = '';
  paintVoPermission();
}

async function answer(permitted) {
  const m = await postJSON('api/voices/vo-permission', { permitted });
  if (m && m.ok) { noteVoPermission(permitted); return; }
  note = 'could not save the answer: ' + ((m && m.error) || 'no answer');
  paintVoPermission();
}

function choices(now) {
  const yes = el('button', 'tut-choice' + (now === 'yes' ? ' on' : ''), 'Yes, I have permission');
  const no  = el('button', 'tut-choice' + (now === 'no' ? ' on' : ''), 'No');
  yes.type = no.type = 'button';
  yes.onclick = () => answer(true);
  no.onclick  = () => answer(false);
  return [yes, no];
}

// Pure: the strip holds the question only while it is unanswered. Absent (an older DLL) asks nothing.
export function renderNotice(host, now) {
  host.replaceChildren();
  if (now === '') {
    const row = el('div', 'tel-row');
    row.append(el('b', '', QUESTION + ' '), el('span', '', WHY + ' '), ...choices(now));
    host.append(row);
  }
  if (note) host.append(el('div', 'tel-row warn', note));
  host.hidden = host.childElementCount === 0;
}

// Pure: the Voices tab's card, which always shows the answer and lets it change.
export function renderCard(host, now) {
  host.textContent = '';
  host.hidden = now === undefined;
  if (now === undefined) return;
  const row = el('div', 'tel-row');
  row.append(el('b', '', QUESTION + ' '), ...choices(now));
  host.append(row, el('p', 'vo-why', WHY + (now === 'yes' ? '' : ' Every voice is stock right now.')));
  if (note) host.append(el('div', 'tel-row warn', note));
}

export function paintVoPermission() {
  const now = currentAnswer(S.status);
  const strip = $('vo-notice');
  if (strip) renderNotice(strip, now);
  const card = $('voice-vo-permission');
  if (card) renderCard(card, now);
}
