// tree.js — the one tree drawer: a root on the left, groups in the middle, leaves on the right.
//
// The NPC pane's relationship graph and the story fact card are the same shape, so there is one
// geometry, measured once. Moved out of world.js's renderEgo unchanged -- test_world_state.mjs pins
// its numbers, and those pins are what say the move changed nothing.
'use strict';

// Row rhythm from the design; the columns are measured, because a hardcoded 860 left a third of the
// card empty. maxW caps the SPAN, not the frame: past about this the branches stretch into flat
// parallel lines and the middle of the card is empty anyway. The tree centres in whatever is left.
const T = { rootX: 78, rightPad: 190, minW: 520, maxW: 1200, rowH: 26, gapH: 18, top: 24, botPad: 14 };
const PAD_X = 32, PAD_Y = 20;   // the frame's padding, which clientWidth/Height include

const svg = (n) => document.createElementNS('http://www.w3.org/2000/svg', n);
function el(n, attrs, text) {
  const e = svg(n);
  for (const k in attrs) e.setAttribute(k, String(attrs[k]));
  if (text !== undefined) e.textContent = text;
  return e;
}

// The three columns for the frame we actually have. Control points are the design's ratios of each
// span, so the curves keep their shape at any width. The root column is widened for the name it has
// to hold -- it is right-anchored, and `guadalupealejandrawelles` ran off the left edge.
function treeGeometry(box, name, rightPad) {
  const w = Math.min(T.maxW, Math.max(T.minW, ((box && box.clientWidth) || 860) - PAD_X));
  const leafX = w - rightPad;
  // Capped so a very long key cannot push the root past the leaves and invert the tree.
  const rootX = Math.min(Math.max(T.rootX, Math.round((name || '').length * 6.6) + 18),
                         Math.max(T.rootX, leafX - 120));
  const groupX = Math.round(rootX + (leafX - rootX) * 0.42);
  return { w, rootX, groupX, leafX };
}

// spec: { root: '<label>', groups: [{ label, cls, rows: [{ id, label, named, onClick }] }] }
// Draws into `g` (an <svg>) measured into `box`. A leaf's whole row is its hit area, and carries
// `data-who` = its id.
export function drawTree(g, box, spec) {
  g.textContent = '';
  const groups = spec.groups.map((grp) => ({ ...grp }));

  // Lay the leaves out first: a group sits at the midpoint of its own people.
  let y = T.top;
  for (const grp of groups) {
    grp.ys = grp.rows.map(() => { const at = y; y += T.rowH; return at; });
    y += T.gapH;
  }
  // THE FRAME IS FIXED, the tree is centred in it. A box that resized on every click made two
  // people impossible to compare; somebody with 24 relationships scrolls instead.
  // The right margin is sized to the longest name actually being drawn -- display names are twice
  // the length of the keys they replaced, and a fixed reserve clipped them.
  const widest = groups.reduce((m, grp) => grp.rows.reduce((mm, r) => Math.max(mm, r.label.length), m), 0);
  const geo = treeGeometry(box, spec.root,
                           Math.min(340, Math.max(T.rightPad, Math.round(widest * 6.2) + 26)));
  const h = Math.max(y - T.gapH + T.botPad, ((box && box.clientHeight) || 0) - PAD_Y);
  // Centre on the LEAF BLOCK, not the padded box: one leaf then sits level with the root.
  const ys = groups.flatMap((grp) => grp.ys);
  const off = ys.length ? h / 2 - (ys[0] + ys[ys.length - 1]) / 2 : 0;
  for (const grp of groups) grp.ys = grp.ys.map((v) => v + off);
  const rootY = h / 2;
  g.setAttribute('viewBox', `0 0 ${geo.w} ${h}`);
  g.setAttribute('width', geo.w);
  g.setAttribute('height', h);

  const bx1 = geo.rootX + (geo.groupX - geo.rootX) * 0.50;
  const bx2 = geo.rootX + (geo.groupX - geo.rootX) * 0.57;
  const tx1 = geo.groupX + (geo.leafX - geo.groupX) * 0.49;
  const tx2 = geo.groupX + (geo.leafX - geo.groupX) * 0.57;

  for (const grp of groups) {
    const gy = (grp.ys[0] + grp.ys[grp.ys.length - 1]) / 2;
    const cls = grp.cls;
    // WIDTH CARRIES THE COUNT, so the shape of somebody's life is readable before any label is.
    g.append(el('path', {
      d: `M ${geo.rootX + 8} ${rootY} C ${bx1} ${rootY}, ${bx2} ${gy}, ${geo.groupX - 7} ${gy}`,
      class: 'r-branch ' + cls, 'stroke-width': 1 + grp.ys.length * 0.45,
    }));
    g.append(el('circle', { cx: geo.groupX, cy: gy, r: 4.5, class: 'r-node ' + cls }));
    g.append(el('text', { x: geo.groupX, y: gy - 11, class: 'r-glabel ' + cls, 'text-anchor': 'middle' },
                  grp.label));
    grp.ys.forEach((ly, i) => {
      g.append(el('path', {
        d: `M ${geo.groupX + 7} ${gy} C ${tx1} ${gy}, ${tx2} ${ly}, ${geo.leafX - 6} ${ly}`,
        class: 'r-twig ' + cls,
      }));
      // A leaf is a door. The whole row is the hit area -- a 3.5px dot is not one -- so the dot,
      // the name and the space after it all act.
      const row = grp.rows[i];
      const leaf = el('g', { class: 'r-leaf', 'data-who': row.id });
      leaf.append(el('rect', { x: geo.leafX - 9, y: ly - 10, width: geo.w - geo.leafX + 1, height: 20,
                               class: 'r-hit' }));
      leaf.append(el('circle', { cx: geo.leafX, cy: ly, r: 3.5, class: 'r-node ' + cls }));
      leaf.append(el('text', { x: geo.leafX + 11, y: ly + 3.5, 'text-anchor': 'start',
                               class: 'r-label' + (row.named === false ? ' r-unnamed' : '') }, row.label));
      if (row.onClick) leaf.onclick = row.onClick;
      g.append(leaf);
    });
  }
  g.append(el('circle', { cx: geo.rootX, cy: rootY, r: 6.5, class: 'r-self' }));
  g.append(el('text', { x: geo.rootX - 13, y: rootY + 4, class: 'r-label r-selflabel', 'text-anchor': 'end' },
                spec.root));
  // A tall tree opens on the root, not on whichever branch happens to be at the top.
  if (box && box.clientHeight) box.scrollTop = Math.max(0, rootY - box.clientHeight / 2);
}
