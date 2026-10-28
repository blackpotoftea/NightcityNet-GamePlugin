// store.js — the shared runtime state, and only that. Each view keeps its OWN state in its own
// module (M, N, C); what lives here is what more than one of them reads.
'use strict';

export const S = {
  tab:     'status',
  live:    false,    // SSE connected            -> "server" light
  ticking: false,    // frame counter advancing  -> "game" light
  status:  null,     // /api/status
  world:   null,     // /api/world
  police:  null,     // /api/police/force -- the map's police layer
  vitals:  null,     // /api/vitals — one row per body the DLL's vitals tick is keeping up with
  events:  [],
  // WIRE types the event stream is hiding right now. Absence means VISIBLE, so a type nobody has
  // heard of yet shows up instead of being silently swallowed. Seeded from EV_TYPES; see status.js.
  evOff:   new Set(),
};

export const MAX_EVENTS = 400;

// CAN THIS BUILD CLONE A VOICE? From /api/status, so a clone button with no cloner behind it is
// never drawn. ABSENT IS NOT FALSE: an older DLL sends no flag and keeps its buttons (§7).
export function canCloneVoices() {
  const h = (S.status && S.status.host) || {};
  return h.ttsClones !== false;
}

// MAY THE GAME'S VO BE CLONED (voices.vo_permission). Absent is not false, as above: an older DLL clones.
export function voClonePermitted() {
  const h = (S.status && S.status.host) || {};
  return typeof h.voPermission !== 'string' || h.voPermission === 'yes';
}

// THE SAMPLE WINDOW THIS SERVICE ACCEPTS, in seconds. `min` 0 = it states no floor; `max` falls back
// to 15, which is what the pane assumed when only Inworld existed. A DLL that sends neither keeps
// exactly the old behaviour.
export function voiceSampleWindow() {
  const h = (S.status && S.status.host) || {};
  const num = (v, dflt) => (typeof v === 'number' && isFinite(v) && v >= 0 ? v : dflt);
  return { min: num(h.voiceMinSeconds, 0), max: num(h.voiceMaxSeconds, 15), service: h.voiceProvider || '' };
}
