// npc-mind.js — the NPC pane's MIND DUMP (docs/design/mind-dump.md): the DLL's text of one person's mind -- the
// sheet that loads, the story trace, the live quests' facts, their memory and the ctx a turn would send. The same
// dump the CET Mind panel appends to data/minddump.log.
//
// Imports nothing from npcs.js: the tab hands in who and a repaint, so neither module cycles.
'use strict';

import { getJSON, postJSON } from '../core/api.js';

export const POLL_MS = 500;
export const WAIT_MS = 30000;   // the game takes it on its next frames; a paused or unloaded game never does

const dumps = new Map();   // list row key -> { state: asking | pending | done | failed, id, npcId, text, why }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export const mindOf = (key) => dumps.get(key) || null;
export function mindBusy(key) {
  const d = dumps.get(key);
  return !!d && (d.state === 'asking' || d.state === 'pending');
}

// One dump per person at a time; a second press while one runs does nothing.
export async function askMind(key, npcId, name, repaint) {
  if (!key || !npcId || mindBusy(key)) return;
  const set = (d) => { dumps.set(key, { npcId, text: '', why: '', ...d }); repaint(); };
  set({ state: 'asking' });
  let r;
  try {
    r = await postJSON('api/npc/mind', { npcId, name: name || '' });
  } catch (e) {
    set({ state: 'failed', why: 'the panel could not reach the mod — is the game running?' });
    return;
  }
  if (!r || !r.ok || !r.id) {
    set({ state: 'failed', why: (r && (r.why || r.error)) || 'the mod refused it' });
    return;
  }
  const id = r.id;
  const until = Date.now() + WAIT_MS;
  set({ state: 'pending', id });
  for (;;) {
    await sleep(POLL_MS);
    if ((dumps.get(key) || {}).id !== id) return;   // superseded
    let s = null;
    try {
      s = await getJSON('api/npc/mind?id=' + encodeURIComponent(id), { timeoutMs: 5000 });
    } catch (e) {
      s = e && e.body ? e.body : null;   // unknown is a 404 with a body
    }
    if (s && s.state === 'done') { set({ state: 'done', id, npcId: s.npcId || npcId, text: s.text || '' }); return; }
    if (s && (s.state === 'failed' || s.state === 'unknown')) {
      set({ state: 'failed', id, why: s.why || 'the dump failed' });
      return;
    }
    if (Date.now() > until) {
      set({ state: 'failed', id, why: `no answer from the game in ${WAIT_MS / 1000} s — is a save loaded and unpaused?` });
      return;
    }
  }
}

export function renderMind(host, key) {
  host.textContent = '';
  const line = (cls, text) => {
    const d = document.createElement('div');
    d.className = cls;
    d.textContent = text;
    host.append(d);
    return d;
  };
  const d = dumps.get(key);
  if (!d) {
    line('txt dim', 'MIND DUMP shows everything their next turn is given and why: the sheet that loads, the story '
                  + 'trace, the live quests\' facts, their memory and the context a turn would send.');
    return;
  }
  if (d.state === 'asking' || d.state === 'pending') {
    line('txt dim', 'dumping ' + d.npcId + '… the game builds their context over the next few frames');
    return;
  }
  if (d.state === 'failed') {
    line('txt mind-bad', 'no dump of ' + d.npcId + ': ' + d.why);
    return;
  }

  const bar = document.createElement('div');
  bar.className = 'mind-bar';
  const said = document.createElement('span');
  said.className = 'mind-said';
  const copy = document.createElement('button');
  copy.className = 'vbtn';
  copy.textContent = 'COPY';
  copy.onclick = async () => {
    try { await navigator.clipboard.writeText(d.text); said.textContent = 'copied'; }
    catch (e) { said.textContent = 'the browser refused the clipboard: ' + String((e && e.message) || e); }
  };
  const save = document.createElement('button');
  save.className = 'vbtn';
  save.textContent = 'DOWNLOAD';
  save.onclick = () => {
    const url = URL.createObjectURL(new Blob([d.text], { type: 'text/plain' }));
    const a = document.createElement('a');
    a.href = url;
    a.download = 'mind-' + d.npcId + '.txt';
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  bar.append(copy, save, said);
  host.append(bar);
  const pre = document.createElement('pre');
  pre.className = 'mind-text';
  pre.textContent = d.text;   // model output inside: text only
  host.append(pre);
}

export function resetMindForTests() { dumps.clear(); }
