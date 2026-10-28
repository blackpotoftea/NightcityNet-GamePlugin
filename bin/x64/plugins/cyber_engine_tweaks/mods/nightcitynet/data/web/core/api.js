// api.js — talking to the DLL. Pure transport: no view knows how a request is made, and this knows
// nothing about what any of them do with the answer.
//
// The SSE stream takes handlers rather than importing the views, which is what keeps this module at
// the bottom of the import graph with nothing cyclic above it.
'use strict';

// TELL THE SERVER WHAT THE BROWSER SAW. A fetch that fails before leaving the browser reaches no
// server and appears in no log -- which is how a connection leak looked like "the panel does not
// load" for a whole session. Best effort, never awaited; a silent failure here is correct.
function reportClientError(path, message) {
  try {
    const line = JSON.stringify({ path, message, href: location.href });
    // sendBeacon, so the report survives the page going away -- which is when it matters most.
    // Resolved off this module, not the page: /wiki/ imports it too.
    if (navigator.sendBeacon) navigator.sendBeacon(new URL('../api/clientlog', import.meta.url), line);
  } catch (e) { /* reporting must never become the failure */ }
}

// THE BODY SURVIVES THE STATUS. This API answers a failure with {ok:false, error} AND a non-2xx
// status; throwing a bare `HTTP 404` threw the sentence away and every caller's per-failure messaging
// collapsed into one string. The Error keeps its shape, but carries the SERVER's sentence when there
// is one, with `status` and `body` attached for anyone branching on them.
//
// `timeoutMs` is OPT-IN: most callers are one-shot reads a person triggered, where a slow answer is
// still the answer they want (a VO clip decode takes seconds). It exists for the POLLERS, where a
// request that never settles leaves an in-flight guard set forever and nothing on screen says so.
// A fetch can hang without failing -- the SSE stream permanently owns one of the browser's six
// connections per host (hazard 10).
export async function getJSON(path, { timeoutMs } = {}) {
  let r;
  const ctl   = (timeoutMs > 0 && typeof AbortController === 'function') ? new AbortController() : null;
  // Named, so the catch can tell a timeout from a refusal -- different faults, different places.
  let timedOut = false;
  const timer = ctl ? setTimeout(() => { timedOut = true; ctl.abort(); }, timeoutMs) : null;
  try {
    r = await fetch(path, { cache: 'no-store', signal: ctl ? ctl.signal : undefined });
  } catch (e) {
    // The transport itself failed. This is the one the server can never see on its own.
    const msg = timedOut ? `no answer in ${timeoutMs} ms` : String((e && e.message) || e);
    reportClientError(path, msg);
    if (timedOut) { const t = new Error(msg); t.timeout = true; throw t; }
    throw e;
  } finally {
    if (timer !== null) clearTimeout(timer);
  }
  if (r.ok) return r.json();
  let body = null;
  try { body = await r.json(); } catch (e) { body = null; }
  const err = new Error((body && body.error) || ('HTTP ' + r.status));
  err.status = r.status;
  err.body = body;
  throw err;
}

// X-NCN is a CSRF guard, not a protocol: a custom header forces a CORS preflight that this server
// never answers, so a POST from any page other than the panel itself never reaches the handler.
// web.token ships empty, which means nothing else is guarding these routes.
// Returns the parsed body on any status that HAS one -- these routes answer {ok:false, error} with a
// 400 or 403, and that body is the whole point. A status with no JSON at all (httplib's own 404 for a
// wrong path, or a dead DLL) becomes a synthetic {ok:false} rather than a raw SyntaxError about an
// unexpected '<', which is what a caller used to print at the user.
export async function postJSON(path, body) {
  const r = await fetch(path, {
    method: 'POST', headers: { 'Content-Type': 'application/json', 'X-NCN': '1' },
    body: JSON.stringify(body),
  });
  try {
    return await r.json();
  } catch (e) {
    return { ok: false, status: r.status,
             error: r.ok ? 'the mod answered with something that is not JSON'
                         : 'the mod refused this request (HTTP ' + r.status + ')' };
  }
}

// A guarded POST whose answer is a FILE: {ok, blob, name, info} on success, where `info` is the route's
// X-Ncn-Report header; on a refusal the route's JSON body is the `info`, so the reason reaches the caller.
export async function postBlob(path, body) {
  const r = await fetch(path, {
    method: 'POST', headers: { 'Content-Type': 'application/json', 'X-NCN': '1' },
    body: JSON.stringify(body),
  });
  if (!r.ok) {
    let info;
    try { info = await r.json(); } catch (e) { info = { ok: false, why: 'the mod refused this request (HTTP ' + r.status + ')' }; }
    return { ok: false, status: r.status, info };
  }
  let info = null;
  try { info = JSON.parse(r.headers.get('X-Ncn-Report') || 'null'); } catch (e) { info = null; }
  const m = /filename="([^"]+)"/.exec(r.headers.get('Content-Disposition') || '');
  return { ok: true, blob: await r.blob(), name: m ? m[1] : '', info };
}

// Opens the event stream and hands every frame to `on`. Reconnection is EventSource's own job --
// there is deliberately no retry code here to get out of step with it.
export function openEvents(path, { onOpen, onError, onMessage }) {
  const es = new EventSource(path);
  es.onopen  = () => onOpen && onOpen();
  es.onerror = () => onError && onError();
  es.onmessage = (e) => {
    let m;
    try { m = JSON.parse(e.data); } catch { return; }
    onMessage && onMessage(m);
  };
  return es;
}
