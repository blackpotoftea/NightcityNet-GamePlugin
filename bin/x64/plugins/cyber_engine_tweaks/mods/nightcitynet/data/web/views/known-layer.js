// known-layer.js — WHICH of the locator's beliefs to draw, and how. No DOM, no imports.
//
// Split out of map-pins.js so it can be tested at all. Everything else in that file needs a live
// <svg> and a basemap; these two decisions need neither, and they are the ones that can be WRONG in
// a way nobody notices: a marker that should have been suppressed just looks like another pin.
'use strict';

// COLOUR IS THE RUNG. "Panam is at the camp" means something different depending on whether we
// watched her walk there or an author wrote it down years ago. Flattening those to one dot would
// re-make, on screen, exactly the mistake the ladder exists to prevent.
// Keep in step with .pin-loc-* in web/css/map.css — the legend is these same colours.
export const SRC_COLOUR = {
  live:      '#4fd08a',   // seen right now
  virtual:   '#b18ae8',   // travelling: a solved journey; position is a function of the clock
  stub:      '#5aa9e6',   // an unstreamed entity answered for itself
  placed:    '#4fb0d0',   // our own copy, standing where we put it
  parked:    '#e2b04a',   // exactly where they stood when the body went away. Was `last_seen`
  last_seen: '#e2b04a',   // the old name for `parked`; a save or an older DLL can still send it
  schedule:  '#7d8697',   // authored. Never observed -- the faintest thing on the map, on purpose
};

const UNKNOWN_COLOUR = '#7d8697';

/**
 * WHAT TO CALL THIS MARKER: the person's name when the feed carried one, the key when it did not.
 *
 * The key is an npcId -- `anon_1000` for a body V kept, which is what we FILE her under and never
 * what she is called. It reached the map because it is the only field the locator row has ever
 * had; the name rides along beside it now (cet/world/WorldFeed.lua), and it is absent exactly when
 * nobody has named that key yet. Printing the id then is the honest answer, so it stays the
 * fallback rather than becoming a blank pin.
 *
 * @param {{name?: string, key?: string}} m
 * @returns {string}
 */
export function label(m) {
  if (!m) return '';
  return (typeof m.name === 'string' && m.name) ? m.name : (m.key || '');
}

/**
 * WHAT THE AUTHORED CAST IS CALLED, indexed by every spelling a locator key can arrive in.
 *
 * The feed can only name somebody the SAVE has named -- a kept crowd NPC. It cannot name Panam,
 * because the bridge's pure read stops at the frozen row and the authored step needs a body's record
 * label to match on, which is exactly what a row for somebody nobody is looking at does not have.
 * So the panel does that half, off the cast it already serves.
 *
 * TWO SPELLINGS PLUS THE ALIASES, because the locator key is the runtime key: 12 of 21 baked
 * characters answer to a voiceTag (`panam`, `judy`) and the rest to their npcId (`Character.Claire`)
 * -- and the voiceTag is not always the npcId minus its prefix (`jackie` for `Character.Jackie_Welles`,
 * `dakota` for `Character.dakota_smith`), which the aliases cover and prefix-stripping does not.
 *
 * EXACT, CASE-INSENSITIVE, AND UNIQUE. No prefix or substring matching, and a spelling two profiles
 * both claim answers NOTHING rather than picking one -- a map that prints the wrong person's name
 * with full confidence is worse than one that prints an id. Measured over the shipped 118 profiles:
 * 444 spellings, zero collisions.
 *
 * @param {Array} rows  /api/npcs
 * @returns {Map<string,string|null>} lowercased spelling -> name (null where two profiles claim it)
 */
export function castIndex(rows) {
  const out = new Map();
  const add = (k, name) => {
    const kk = (typeof k === 'string' ? k : '').trim().toLowerCase();
    if (!kk) return;
    if (out.has(kk) && out.get(kk) !== name) out.set(kk, null);
    else out.set(kk, name);
  };

  for (const r of (Array.isArray(rows) ? rows : [])) {
    // default.prompt is the fallback every unauthored body lands on, not a person. Indexing it would
    // name whoever happens to key on it.
    if (!r || r.isDefault) continue;
    const name = (typeof r.name === 'string' ? r.name : '').trim();
    if (!name) continue;
    const id = typeof r.npcId === 'string' ? r.npcId : '';
    add(id, name);
    if (id.toLowerCase().startsWith('character.')) add(id.slice('Character.'.length), name);
    for (const a of (Array.isArray(r.aliases) ? r.aliases : [])) add(a, name);
  }
  return out;
}

/**
 * The cast's name for a locator key, or '' when the cast does not claim it (every `anon_*` key, and
 * anything ambiguous).
 * @param {Map<string,string|null>|null} cast  from castIndex()
 * @param {string} key
 * @returns {string}
 */
export function castName(cast, key) {
  if (!cast || typeof key !== 'string' || !key) return '';
  return cast.get(key.trim().toLowerCase()) || '';
}

/**
 * What one NEARBY row is called. Three sources, in the order they deserve.
 *
 * The BODY first: it was resolved this frame off somebody we can see. In practice the feed already
 * prefers that same name (WorldFeed's `liveName`), so this branch is a guard rather than a path --
 * kept deliberately, so the page does not silently depend on that ordering staying true in the
 * bridge. Then the FEED, which is the only thing that can speak for a kept NPC, whose name exists
 * nowhere but the save. Then the authored CAST, which the feed cannot reach.
 *
 * '' when nobody has named this key. That is not a failure -- it is the state in which the id is
 * the honest label, and the caller falls back to it.
 *
 * @returns {string}
 */
export function rowName(row, body, cast) {
  if (!row) return '';
  const fromBody = body && typeof body.name === 'string' ? body.name : '';
  const fromFeed = typeof row.name === 'string' ? row.name : '';
  return fromBody || fromFeed || castName(cast, row.key);
}

/**
 * WHICH ROWS THE NEARBY LIST SHOWS, named, filtered, sorted and cut -- the whole decision, with no
 * DOM, for the same reason knownMarkers lives here: rendering is visible when it is wrong and this
 * is not.
 *
 * THE ORDER IS THE FEATURE. Filter, THEN sort, THEN cut. The list is capped, so a search that ran
 * after the cut could only ever find people who were already on screen -- which is the opposite of
 * what a search is for, and it would look exactly like a working one right up until you searched
 * for somebody two districts away. That property is invisible in a browser and pinned in the test.
 *
 * @param {Array} known   feed rows: { key, name, src, x, y, distM, ageS, ... }
 * @param {Array} npcs    streamed bodies: { id, name, ... }
 * @param {Map|null} cast from castIndex()
 * @param {string} query  what is typed in the search box; '' shows everything
 * @param {number} limit  how many rows the list may hold
 * @returns {{rows: Array, total: number, matched: number}} rows carry a resolved `name` ('' if none)
 */
export function nearbyRows(known, npcs, cast, query, limit) {
  const byId = new Map();
  for (const n of (Array.isArray(npcs) ? npcs : [])) if (n && n.id) byId.set(n.id, n);

  const all = (Array.isArray(known) ? known : []).filter((k) => k && typeof k.key === 'string' && k.key);
  const named = all.map((k) => ({ ...k, name: rowName(k, byId.get(k.key), cast) }));

  // Key AND name: plenty of rows have only a key, and then the id is the only thing there is to
  // type. Both are matched as substrings so a partial name finds somebody.
  const q = (typeof query === 'string' ? query : '').trim().toLowerCase();
  const hits = q ? named.filter((k) => k.key.toLowerCase().includes(q) || k.name.toLowerCase().includes(q))
                 : named;

  const cap = (typeof limit === 'number' && limit > 0) ? limit : 40;
  const rows = hits.slice().sort((a, b) => (a.distM ?? 1e9) - (b.distM ?? 1e9)).slice(0, cap);
  return { rows, total: all.length, matched: hits.length };
}

/**
 * Group markers that would overlap on screen into one.
 *
 * WHY. Six characters share a block in Watson. At any zoom that shows the city, their pins land on
 * top of each other and their names stack into a wall -- and the pin has to be big enough to read a
 * face in, which makes the overlap worse, not better. Nudging the labels apart helps the text and
 * does nothing for the pins.
 *
 * So collapse them: one marker, a count, and the names it stands for. Zooming in shrinks the radius
 * in world units, so a cluster splits back into individuals exactly when there is room for them --
 * which is also what makes "zoom in to see who" a real answer rather than advice.
 *
 * FIRST-WINS, NOT CENTROID. The cluster sits on a real person's position instead of an average of
 * several, because an average is a place nobody is -- the same reason the store never averages two
 * readings for one key. The leader is the nearest to V, since the list arrives sorted that way.
 *
 * MEMBERS ARE LABELS, NOT KEYS. The tooltip on a cluster is the one place a reader learns who the
 * count stands for, and "anon_1000, anon_1043" answers a question nobody asked. The id is still the
 * label when nobody has named that key -- see label() below.
 *
 * `memberKeys` rides alongside, in the same order, because the id is what you paste into a memory
 * query and a clustered pin is otherwise the one mark on the map that carries no id at all -- you
 * would have to zoom until the cluster split to read it.
 *
 * @param {Array}  markers  from knownMarkers()
 * @param {number} radius   world units within which two markers are "the same spot"
 * @returns {Array} { ...leader, count, members: [name-or-key,...], memberKeys: [key,...] }
 */
export function clusterMarkers(markers, radius) {
  const out = [];
  const taken = new Array(markers.length).fill(false);
  const r2 = radius * radius;

  for (let i = 0; i < markers.length; i++) {
    if (taken[i]) continue;
    const lead = markers[i];
    const members = [label(lead)];
    const memberKeys = [lead.key || ''];
    taken[i] = true;

    for (let j = i + 1; j < markers.length; j++) {
      if (taken[j]) continue;
      const dx = markers[j].x - lead.x, dy = markers[j].y - lead.y;
      if (dx * dx + dy * dy <= r2) {
        taken[j] = true;
        members.push(label(markers[j]));
        memberKeys.push(markers[j].key || '');
      }
    }
    out.push({ ...lead, count: members.length, members, memberKeys });
  }
  return out;
}

/**
 * The markers to draw for `known`, given the bodies already drawn from `npcs`.
 *
 * A LIVE ROW THAT IS ALREADY A BODY PIN IS DROPPED. Drawing both puts two marks on one person, and a
 * map that shows two Panams is the same failure we spent a day teaching the locator not to report --
 * only now we would be the ones inventing it.
 *
 * Non-live rows are never suppressed: `last_seen` at the same key is a claim about a body that is
 * NOT there, which is precisely what this layer exists to show.
 *
 * @param {Array} known  rows from the feed: { key, name, src, body, x, y, ... }
 * @param {Array} npcs   bodies already pinned: { id, ... }
 * @param {Map|null} cast  from castIndex(), for the keys the feed cannot name itself
 * @returns {Array} { key, name, src, x, y, colour, isCopy }
 */
export function knownMarkers(known, npcs, cast) {
  const rows = Array.isArray(known) ? known : [];
  const drawn = new Set();
  for (const n of (Array.isArray(npcs) ? npcs : [])) if (n && n.id) drawn.add(n.id);

  const out = [];
  for (const k of rows) {
    if (!k || typeof k.x !== 'number' || typeof k.y !== 'number') continue;
    if (k.src === 'live' && drawn.has(k.key)) continue;
    out.push({
      // The FEED first: it speaks for the save, where a kept NPC's name is the only copy there is.
      // The cast only answers for keys somebody authored, which are never the same keys.
      key: k.key, name: k.name || castName(cast, k.key), src: k.src, x: k.x, y: k.y,
      colour: SRC_COLOUR[k.src] || UNKNOWN_COLOUR,
      // Only ever set on a live read: `copy` is a body WE spawned, `engine` the game's own. Worth
      // seeing, because two of somebody happens and this says which one you are looking at.
      isCopy: k.body === 'copy',
    });
  }
  return out;
}
