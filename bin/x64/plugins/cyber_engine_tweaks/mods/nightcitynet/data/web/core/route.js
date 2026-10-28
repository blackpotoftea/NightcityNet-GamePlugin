// route.js — the panel's address: `#tab`, or `#tab/<key>` for a tab opened on one thing (the NPC
// page's "edit" opens the Voices tab on that NPC's voice). Pure, so it is tested without booting
// app.js, whose import starts the pollers.
'use strict';

export function parseRoute(hash) {
  const s = String(hash || '').replace(/^#/, '');
  const at = s.indexOf('/');
  if (at < 0) return { tab: s, key: '' };
  let key = s.slice(at + 1);
  // A malformed escape is kept as typed rather than thrown: the address bar is user input.
  try { key = decodeURIComponent(key); } catch (e) { /* kept as typed */ }
  return { tab: s.slice(0, at), key };
}

export function routeHash(tab, key) {
  return '#' + tab + (key ? '/' + encodeURIComponent(key) : '');
}
