// vision.js — the frame the model sees, and what it said about it.
//
// This tab exists because CET cannot draw an image: the debug menu can grab a frame but not show
// one, so the picture and its description live here (docs/design/npc-vision.md §7).
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';

export const MARKUP = `
    <div class="card grow">
      <div class="card-head">
        <span>FRAME</span>
        <span class="right" id="vis-meta"></span>
        <button id="vis-grab" type="button">grab + describe</button>
      </div>
      <div class="db-body" style="text-align:center">
        <img id="vis-img" alt="no frame yet"
             style="max-width:100%;border:1px solid var(--line,#333);display:none">
        <div id="vis-empty" class="dim">no frame yet — press grab</div>
      </div>
    </div>

    <div class="card">
      <div class="card-head"><span>DESCRIPTION</span><span class="right" id="vis-model"></span></div>
      <div class="db-body" id="vis-text" style="white-space:pre-wrap"></div>
    </div>`;

// Polled while the tab is open: every camera path (lens, photo, screen, light meter) publishes here, not
// only the button. The image reloads only when `seq` moves.
const POLL_MS = 2000;
const POLL_TIMEOUT_MS = 4000;
// `said` is the button's own answer: kept, and labelled, once another camera has replaced its frame.
const V = { timer: null, busy: false, seq: -1, said: null };

export function wire() {
  $('vis-grab').onclick = () => describe();
}

function render(s) {
  if (!s) return;
  $('vis-model').textContent = s.model || 'no vision_model set';

  const meta = [];
  if (s.source) meta.push(s.source);
  if (s.bytes) meta.push(`${Math.round(s.bytes / 1024)} KB`);
  if (s.grabMs) meta.push(`grab ${Math.round(s.grabMs)} ms`);
  if (s.describeMs) meta.push(`describe ${Math.round(s.describeMs)} ms`);
  if (!s.capture) meta.push('no capture (old plugin?)');
  $('vis-meta').textContent = meta.join('  ·  ');

  if (!s.has) {
    V.seq = -1;
    $('vis-img').style.display = 'none';
    $('vis-empty').style.display = '';
  } else if (s.seq !== V.seq) {
    V.seq = s.seq;
    // Cache-bust: the path never changes but the bytes do, every capture.
    $('vis-img').src = `api/vision/frame.jpg?t=${Date.now()}`;
    $('vis-img').style.display = '';
    $('vis-empty').style.display = 'none';
  }
  const earlier = V.said && V.said.seq !== s.seq ? `[about an earlier frame]\n${V.said.text}` : '';
  $('vis-text').textContent = s.error ? `ERROR: ${s.error}` : (s.description || earlier);
}

// Started on tab entry, before the first read, so a stopPoll during that read has a timer to stop.
export function loadVision() {
  if (V.timer === null) V.timer = setInterval(() => { if (!document.hidden) poll(); }, POLL_MS);
  poll();
}

export function stopPoll() {
  if (V.timer !== null) { clearInterval(V.timer); V.timer = null; }
}

async function poll() {
  if (V.busy) return;
  V.busy = true;
  try {
    const s = await getJSON('api/vision', { timeoutMs: POLL_TIMEOUT_MS });
    if (V.timer !== null) render(s);
  } catch (e) {
    $('vis-meta').textContent = `no answer from the mod: ${e}`;
  } finally {
    V.busy = false;
  }
}

async function describe() {
  const btn = $('vis-grab');
  btn.disabled = true;
  btn.textContent = 'grabbing…';
  $('vis-text').textContent = '';
  V.said = null;
  try {
    const s = await postJSON('api/vision/describe', { maxEdge: 1024, quality: 82, nearby: [] });
    if (s && s.description) V.said = { seq: s.seq, text: s.description };
    render(s);
  } catch (e) {
    $('vis-text').textContent = `ERROR: ${e}`;
  } finally {
    btn.disabled = false;
    btn.textContent = 'grab + describe';
  }
}
