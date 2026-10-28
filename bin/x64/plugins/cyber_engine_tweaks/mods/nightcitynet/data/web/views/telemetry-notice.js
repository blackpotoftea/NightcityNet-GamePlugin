// telemetry-notice.js — the engine asks the metrics question again, or a newer release exists: a strip
// under the title bar. The answer goes through the same guarded route as the setup's Settings page.
// docs/design/telemetry.md §3.3.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';

let note = '';

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
}

async function answer(share) {
  const m = await postJSON('api/telemetry/consent', { share });
  note = m && m.ok ? (m.note || '') : 'could not save the answer: ' + ((m && m.error) || 'no answer');
  pollTelemetry();
}

// Pure: what the strip holds for one /api/telemetry answer.
export function render(host, t) {
  host.replaceChildren();
  if (t && t.promptDue) {
    const row = el('div', 'tel-row');
    const yes = el('button', 'tut-choice', 'Yes, share');
    const no  = el('button', 'tut-choice', 'No');
    yes.type = no.type = 'button';
    yes.onclick = () => answer(true);
    no.onclick  = () => answer(false);
    row.append(el('b', '', 'Share anonymous metrics? '),
               el('span', '', 'Latency and error rates of the AI, speech generation and speech recognition. No '
                              + 'audio and no text is ever sent or stored, and nothing that identifies you. '), yes, no);
    host.append(row);
  }
  if (t && t.update && t.update.version) {
    const row = el('div', 'tel-row');
    row.append(el('b', '', 'NightCityNet ' + t.update.version + ' is out'),
               el('span', '', ' (you have ' + (t.update.current || '?') + '). '));
    if (t.update.url) {
      const a = el('a', '', 'Get it');
      a.href = t.update.url; a.target = '_blank'; a.rel = 'noopener';
      row.append(a);
    }
    host.append(row);
  }
  if (note) host.append(el('div', 'tel-row warn', note));
  host.hidden = host.childElementCount === 0;
}

export async function pollTelemetry() {
  const host = $('tel-notice');
  if (!host) return;
  let t = null;
  try { t = await getJSON('api/telemetry'); } catch (e) { t = null; }
  render(host, t);
}
