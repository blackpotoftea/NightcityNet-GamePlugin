// story-graph.js — one person's world state drawn as a directed graph: facts on the left, their
// ladders in the middle with the rungs in file order, and who each ladder is about on the right.
// docs/design/story-graph.md §3.
//
// A LAYERED GRAPH, not a tree: a fact read by five rungs is drawn once with five arrows, and a
// ladder keeps its order top to bottom because order decides the winner. The columns are known up
// front, so the layout is computed here -- no graph library, the panel has no build step.
//
// Draws what the server resolved. Nothing here decides whether a condition holds.
'use strict';

const NS = 'http://www.w3.org/2000/svg';
const G = { pad: 16, headH: 24, rowH: 22, gap: 14, factRowH: 20, junction: 22, outW: 190, minLadW: 360, maxLadW: 560 };
const CH = 6.4;   // one character of the 11px mono face, near enough to size columns by

function el(n, attrs, text) {
  const e = document.createElementNS(NS, n);
  for (const k in attrs) e.setAttribute(k, String(attrs[k]));
  if (text !== undefined) e.textContent = text;
  return e;
}
function titled(e, text) { e.append(el('title', {}, text)); return e; }
const clip = (s, n) => (s.length > n ? s.slice(0, Math.max(1, n - 1)) + '…' : s);

// Every leaf in a condition tree, with the chain of groups above it: [{ leaf, path:[group...] }].
function leaves(n, path = [], out = []) {
  if (!n || n.malformed) return out;
  for (const k of ['all', 'any']) {
    if (!n[k]) continue;
    const g = { op: k, hit: n.hit, node: n };
    for (const c of n[k]) leaves(c, [...path, g], out);
    return out;
  }
  if (n.fact) out.push({ leaf: n, path });
  return out;
}

// model: { person, gate:{has,met,when}|null, ladders:[{key,title,kind,targetNid,targetLabel,
//          dominated,expanded,moved,status,rungs:[{i,when,hit,winner,reason,prose,veiled}]}],
//          overrides, spoilers }
// on:    { fact(name), flip(name, live), toggle(key), pick(nid), reveal(key, i) }
export function drawStoryGraph(g, box, model, on) {
  g.textContent = '';
  const defs = el('defs', {});
  const marker = (id, path) => {
    const m = el('marker', { id, viewBox: '0 0 10 10', refX: 9, refY: 5, markerWidth: 7, markerHeight: 7,
                             orient: 'auto-start-reverse' });
    m.append(el('path', { d: path, class: 'sg-mark' }));
    defs.append(m);
  };
  marker('sg-arrow', 'M 0 1 L 9 5 L 0 9 z');
  // "has NOT happened": a blunt end, the inhibitor arc of a Petri net.
  marker('sg-bar', 'M 7 0 L 9 0 L 9 10 L 7 10 z');
  g.append(defs);

  // ---- column widths, from what has to fit --------------------------------------------------
  const factNames = new Set();
  for (const L of model.ladders) for (const r of L.rungs) for (const x of leaves(r.when)) factNames.add(x.leaf.fact);
  if (model.gate && model.gate.when) for (const x of leaves(model.gate.when)) factNames.add(x.leaf.fact);
  const longest = [...factNames].reduce((m, n) => Math.max(m, n.length), 8);
  const factW = Math.round((longest + 6) * CH) + 24;
  const frame = (box && box.clientWidth) || 1100;
  const ladW = Math.max(G.minLadW, Math.min(G.maxLadW, frame - 2 * G.pad - factW - 110 - G.outW));
  const factX = G.pad + factW;                 // where a fact's dot sits; its label is right-aligned before it
  const ladX = factX + 110;                    // the junction zone sits between
  const outX = ladX + ladW + 60;
  const W = outX + G.outW;

  // ---- the middle column: the gate, then the ladders -------------------------------------------
  let y = G.pad;
  const boxes = [];
  const push = (L, rows, isGate) => {
    const top = y;
    y += G.headH;
    const laid = rows.map((r) => { const ry = y + G.rowH / 2; y += G.rowH; return { r, y: ry }; });
    if (!laid.length) { laid.push({ r: null, y: y + G.rowH / 2 }); y += G.rowH; }
    boxes.push({ L, rows: laid, top, bottom: y, gate: isGate });
    y += G.gap;
  };
  if (model.gate) {
    const gate = model.gate;
    const text = !gate.has ? 'knew V before the game began (no rule)' : gate.met ? 'has met V' : 'has NOT met V';
    push({ key: '__gate', title: 'knowsV', kind: 'gate', status: gate.met ? 'resolved' : 'withheld' },
         [{ i: 0, when: gate.has ? gate.when : null, hit: gate.met, winner: true, prose: text, veiled: false }], true);
  }
  for (const L of model.ladders) {
    const rows = L.expanded ? L.rungs : L.rungs.filter((r) => r.winner);
    push(L, rows, false);
  }
  let H = y;

  // ---- the left column: every fact once, placed near what it feeds ---------------------------
  // Targets first, then each fact's y is the mean of its targets' -- fewer crossings than any fixed
  // order -- and pushed down just enough not to overlap.
  const facts = new Map();   // name -> { live, over, ys:[], neg }
  const wires = [];          // { fact | fromJ, to:{x,y}, hit, neg }
  const junctions = [];      // { x, y, op, hit, to:{x,y} }
  for (const b of boxes) {
    for (const row of b.rows) {
      if (!row.r || !row.r.when) continue;
      const rungIn = { x: ladX, y: row.y };
      const made = new Map();   // group node -> junction
      const junctionFor = (path) => {
        let to = rungIn;
        path.forEach((grp, depth) => {
          let j = made.get(grp.node);
          if (!j) {
            const siblings = [...made.values()].filter((o) => o.depth === depth).length;
            j = { x: ladX - 34 - depth * G.junction, y: row.y + siblings * 7, op: grp.op, hit: grp.hit, to, depth };
            made.set(grp.node, j);
            junctions.push(j);
          }
          to = j;
        });
        return to;
      };
      for (const { leaf, path } of leaves(row.r.when)) {
        const to = junctionFor(path);
        const f = facts.get(leaf.fact) || { live: leaf.live, ys: [], name: leaf.fact };
        f.ys.push(to.y);
        facts.set(leaf.fact, f);
        wires.push({ fact: leaf.fact, to, hit: leaf.hit, neg: !!leaf.neg,
                     label: `${leaf.fact} ${leaf.op} ${leaf.value}${leaf.live !== undefined ? ' — now ' + leaf.live : ''}` });
      }
    }
  }
  const order = [...facts.values()].map((f) => ({ ...f, want: f.ys.reduce((a, b) => a + b, 0) / f.ys.length }))
                                   .sort((a, b) => a.want - b.want);
  let last = G.pad - G.factRowH;
  for (const f of order) {
    f.y = Math.max(f.want, last + G.factRowH);
    last = f.y;
    facts.get(f.name).y = f.y;
  }
  H = Math.max(H, last + G.factRowH + G.pad);

  g.setAttribute('viewBox', `0 0 ${W} ${H}`);
  g.setAttribute('width', W);
  g.setAttribute('height', H);

  // ---- wires first, so nodes sit on top of them ----------------------------------------------
  const curve = (x1, y1, x2, y2) => {
    const mx = (x1 + x2) / 2;
    return `M ${x1} ${y1} C ${mx} ${y1}, ${mx} ${y2}, ${x2} ${y2}`;
  };
  for (const w of wires) {
    const f = facts.get(w.fact);
    const p = el('path', { d: curve(factX + 6, f.y, w.to.x - 4, w.to.y),
                           class: 'sg-e ' + (w.hit === true ? 'sg-true' : w.hit === false ? 'sg-false' : ''),
                           'marker-end': w.neg ? 'url(#sg-bar)' : 'url(#sg-arrow)' });
    g.append(titled(p, w.label));
  }
  for (const j of junctions) {
    g.append(el('path', { d: curve(j.x + 5, j.y, j.to.x - 4, j.to.y),
                          class: 'sg-e ' + (j.hit === true ? 'sg-true' : j.hit === false ? 'sg-false' : ''),
                          'marker-end': 'url(#sg-arrow)' }));
  }

  // ---- the ladders -------------------------------------------------------------------------------
  const proseChars = Math.floor((ladW - 70) / CH);
  const personOut = [];
  for (const b of boxes) {
    const L = b.L;
    const grp = el('g', { class: 'sg-ladder' + (L.moved ? ' sg-moved' : '') + (b.gate ? ' sg-gatebox' : '') });
    if (L.key) grp.setAttribute('data-ladder', L.key);   // the ledger's "ladder ↑" scrolls to it
    grp.append(el('rect', { x: ladX, y: b.top, width: ladW, height: b.bottom - b.top, rx: 5, class: 'sg-box' }));
    // DOMINANCE, shown once per ladder: a stripe in the gate's colour on every V-relative ladder.
    if (L.dominated && model.gate) {
      grp.append(el('rect', { x: ladX, y: b.top, width: 4, height: b.bottom - b.top,
                              class: 'sg-stripe ' + (model.gate.met ? 'sg-met' : 'sg-unmet') }));
    }
    const head = el('g', { class: 'sg-head' });
    head.append(el('rect', { x: ladX, y: b.top, width: ladW, height: G.headH, class: 'sg-hit' }));
    const count = b.gate ? '' : (L.expanded ? '▾ ' : `▸ ${L.rungs.length} rungs · `);
    head.append(el('text', { x: ladX + 10, y: b.top + 16, class: 'sg-title' }, `${L.title}`));
    head.append(el('text', { x: ladX + ladW - 8, y: b.top + 16, class: 'sg-status', 'text-anchor': 'end' },
                  `${count}${L.status || (L.kind === 'events' ? 'accumulates' : '')}`));
    if (!b.gate) head.onclick = () => on.toggle(L.key);
    grp.append(head);
    for (const row of b.rows) {
      const r = row.r;
      if (!r) {
        grp.append(el('text', { x: ladX + 26, y: row.y + 4, class: 'sg-row sg-none' }, '(nothing matched)'));
        continue;
      }
      const cls = 'sg-row' + (r.winner ? ' sg-win' : '') + (r.hit && !r.winner ? ' sg-hitrow' : '') +
                  (r.reason === 'unreached' ? ' sg-unreached' : '');
      grp.append(el('text', { x: ladX + 10, y: row.y + 4, class: 'sg-marker' }, r.winner ? '★' : r.hit ? '✓' : '·'));
      const t = el('text', { x: ladX + 26, y: row.y + 4, class: cls + (r.veiled ? ' sg-veil' : '') },
                   (b.gate ? '' : `#${r.i} `) + (r.when === null && !b.gate ? '(otherwise) ' : '') + clip(r.prose, proseChars));
      titled(t, r.prose + (r.reason ? `  [${r.reason}]` : ''));
      if (r.veiled) t.onclick = () => on.reveal(L.key, r.i);
      grp.append(t);
    }
    g.append(grp);
    if (!b.gate) {
      const mid = b.top + G.headH / 2;
      if (L.targetLabel) personOut.push({ y: mid, label: L.targetLabel, nid: L.targetNid, from: b });
      else personOut.push({ y: mid, self: true, from: b });
    }
  }

  // ---- the right column: who each ladder is about ----------------------------------------------
  const selfYs = personOut.filter((o) => o.self).map((o) => o.y);
  const selfY = selfYs.length ? (selfYs[0] + selfYs[selfYs.length - 1]) / 2 : G.pad + 20;
  for (const o of personOut) {
    const ty = o.self ? selfY : o.y;
    g.append(el('path', { d: curve(ladX + ladW, o.y, outX - 8, ty), class: 'sg-e sg-out', 'marker-end': 'url(#sg-arrow)' }));
  }
  const person = (x, y2, label, cls, nid) => {
    const n = el('g', { class: 'sg-person ' + cls, 'data-nid': nid || '' });
    n.append(el('circle', { cx: x, cy: y2, r: 7 }));
    n.append(el('text', { x: x + 12, y: y2 + 4 }, clip(label, 24)));
    if (nid) n.onclick = () => on.pick(nid);
    g.append(n);
  };
  person(outX, selfY, model.person.label, 'sg-self');
  for (const o of personOut) if (!o.self) person(outX, o.y, o.label, 'sg-other', o.nid);

  // ---- the facts, on top -------------------------------------------------------------------------
  for (const [name, f] of facts) {
    const over = name in (model.overrides || {});
    const n = el('g', { class: 'sg-fact' + (f.live > 0 ? ' sg-set' : ' sg-unset') + (over ? ' sg-over' : ''), 'data-fact': name });
    const label = el('text', { x: factX - 10, y: f.y + 4, 'text-anchor': 'end', class: 'sg-factname' },
                     `${name} = ${f.live === undefined ? '?' : f.live}`);
    label.onclick = () => on.fact(name);
    titled(label, 'what does this fact change?');
    const dot = el('circle', { cx: factX, cy: f.y, r: 5, class: 'sg-dot' });
    if (model.spoilers && f.live !== undefined) {
      dot.onclick = () => on.flip(name, f.live);
      titled(dot, over ? 'drop the override' : 'what if it were otherwise?');
    }
    n.append(label, dot);
    g.append(n);
  }
  for (const j of junctions) {
    const n = el('g', { class: 'sg-junction' + (j.hit === true ? ' sg-true' : '') });
    n.append(el('circle', { cx: j.x, cy: j.y, r: 6 }));
    n.append(el('text', { x: j.x, y: j.y + 3.5, 'text-anchor': 'middle' }, j.op === 'all' ? '∧' : '∨'));
    g.append(n);
  }
  return { width: W, height: H, facts: facts.size, junctions: junctions.length, ladders: boxes.length };
}
