// npcPhases.js — one person, more than one self, on the NPC sheet: which phase is drawn, what that phase's sheet
// reads as, and where an edit to it is written. docs/design/profile-phases.md §4.
//
// The merge is the brain's own rule (identity/ProfilePhase.cpp ResolvePhase): the top level, the phase's keys laid
// over it, `voice` one level deep. Drawn the same way here so the panel shows what the model is handed.

// The phase drawn for each npcId; '' = the default. Kept across a re-open so SAVE lands back on the same phase.
const picked = new Map();

export function phasesOf(p) {
  return (p && Array.isArray(p.phases)) ? p.phases.filter((ph) => ph && typeof ph.id === 'string' && ph.id) : [];
}

export function defaultPhase(p) {
  const d = phasesOf(p).find((ph) => !ph.when);
  return d ? d.id : '';
}

export function pickedPhase(npcId, p) {
  const want = picked.get(npcId);
  const ids  = phasesOf(p).map((ph) => ph.id);
  return want && ids.includes(want) ? want : defaultPhase(p);
}

export function pickPhase(npcId, id) { picked.set(npcId, id); }

// The sheet this phase reads as, and which keys the phase itself sets (the rest are the top level's).
export function phaseSheet(p, id) {
  const sheet = { ...p };
  delete sheet.phases;
  const own = new Set();
  const ph  = phasesOf(p).find((x) => x.id === id);
  if (!ph) return { sheet, own };
  for (const [k, v] of Object.entries(ph)) {
    if (k === 'id' || k === 'when') continue;
    own.add(k);
    if (k === 'voice' && v && typeof v === 'object' && sheet.voice && typeof sheet.voice === 'object') {
      sheet.voice = { ...sheet.voice, ...v };
    } else {
      sheet[k] = v;
    }
  }
  return { sheet, own };
}

// THE WHOLE SHEET, with `edits` written where they belong: into the phase when it is not the default or when it
// already sets that key, else onto the top level -- the default phase's prose IS the top level. SetProfile replaces
// rather than merges, so the result carries everything else untouched, the other phases included.
export function writePhase(p, id, edits) {
  const out = { ...p };
  const list = phasesOf(p);
  const at = list.findIndex((ph) => ph.id === id);
  if (at < 0) return Object.assign(out, edits);
  const isDefault = !list[at].when;
  const phase = { ...list[at] };
  for (const [k, v] of Object.entries(edits)) {
    if (isDefault && !(k in phase)) out[k] = v;
    else phase[k] = v;
  }
  out.phases = p.phases.map((ph) => (ph === list[at] ? phase : ph));
  return out;
}

// What a phase is called on its button: its id and what switches it on.
export function phaseLabel(ph) {
  return ph.when && ph.when.fact ? ph.id + ' · ' + ph.when.fact : ph.id + ' · default';
}

// The switch over the sheet. `onPick(id)` redraws; nothing here fetches.
export function phaseBar(p, current, onPick) {
  const bar = document.createElement('div');
  bar.className = 'npc-phases';
  const h = document.createElement('span');
  h.className = 'npc-phases-h';
  h.textContent = 'phase';
  bar.append(h);
  for (const ph of phasesOf(p)) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'npc-phase' + (ph.id === current ? ' on' : '');
    b.textContent = phaseLabel(ph);
    b.onclick = () => { if (ph.id !== current) onPick(ph.id); };
    bar.append(b);
  }
  return bar;
}
