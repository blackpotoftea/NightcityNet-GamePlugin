// map-marks.js — one way to put a mark on the map, shared by the people layer and the places layer.
//
// WHY THIS EXISTS. Both layers had grown their own copy of the same four things — an `svgEl` helper,
// a screen-pixels-to-world conversion, a label offset, and a colour — and both had the same defect:
// a bare coloured shape and a bare coloured label, drawn straight onto a basemap made of white
// roads. On the road they vanish; off it they are fine. That reads as "the marks are broken" and it
// is really "nothing separates the mark from what is under it".
//
// THE FIX IS THE HALO, and it is why this is a module rather than a bigger constant. Every mark gets
// a dark disc behind it and every label a dark stroke behind its fill (`paint-order: stroke`, so the
// outline goes UNDER the glyph and the letterform keeps its colour). Applied in one place, both
// layers get it; applied per layer, the next layer forgets.
//
// SCREEN PIXELS, ALWAYS. Everything here takes a size in px and multiplies by metres-per-pixel on
// the way out, because the SVG's user units are world metres. A mark sized in world units is a
// 6-metre box: a speck at city zoom and a building at street zoom. This is the same rule the street
// labels and the stroke taper follow in map.js.
'use strict';

const NS = 'http://www.w3.org/2000/svg';

// The basemap's own ground. A halo in this colour reads as the mark being cut out of the city
// rather than as a second shape stacked on it.
export const HALO = '#070a10';

// User units per screen pixel. NOT viewBox.width/clientWidth: preserveAspectRatio letterboxes, so
// the real scale is min(cw/vbW, ch/vbH) and the width-only guess drew every mark at half size.
// Returns 0 when unmeasurable (no CTM before layout, or in a display:none tab) -- skip, never guess.
export function uupp(svg) {
  const ctm = svg && svg.getScreenCTM && svg.getScreenCTM();
  return ctm && ctm.a > 0 ? 1 / ctm.a : 0;
}

// Client (mouse) coordinates -> SVG user units. Same reason as uupp: with the viewBox letterboxed
// inside the element, the content's left edge is NOT the element's left edge, so a fraction taken
// from getBoundingClientRect anchors a zoom to the wrong point.
export function clientToUser(svg, clientX, clientY) {
  const ctm = svg && svg.getScreenCTM && svg.getScreenCTM();
  if (!ctm || !(ctm.a > 0)) return null;
  const inv = ctm.inverse();
  return { x: clientX * inv.a + clientY * inv.c + inv.e, y: clientX * inv.b + clientY * inv.d + inv.f };
}

export function svgEl(tag, attrs) {
  const e = document.createElementNS(NS, tag);
  for (const k in attrs) if (attrs[k] != null) e.setAttribute(k, attrs[k]);
  return e;
}

// Rough glyph advance as a fraction of font-size, for the panel's mono stack. map-pins.js already
// sizes labels this way for collision; measuring would force a layout per label.
const ADVANCE = 0.62;
const CHIP_FILL = '#0c1017';

/**
 * A label on a CHIP -- rounded backdrop, hairline border in the label's own colour. A halo alone
 * loses against the basemap once the roads are real widths and a white arterial runs under the
 * text; a filled chip does not, and the border is what makes it read as one object while the map
 * moves under it. Returns a <g>; callers append it like any node.
 *
 * Left-anchored only, which is every caller: `x` is where the text starts.
 */
export function chipText({ x, y, fill, px, mpp, opacity }, text) {
  const chip = makeChip(fill, text, opacity);
  placeChip(chip, x, y, px, mpp);
  return chip.g;
}

// The same chip, kept as its parts, for a caller that repositions rather than rebuilds -- the
// places layer holds its marks across every camera change (see makeMark).
export function makeChip(fill, text, opacity) {
  const g = svgEl('g', { opacity: opacity == null ? null : String(opacity) });
  const rect = svgEl('rect', {
    rx: '2', fill: CHIP_FILL, 'fill-opacity': '0.88',
    stroke: fill, 'stroke-width': '1', 'stroke-opacity': '0.55',
    'vector-effect': 'non-scaling-stroke',
  });
  const t = svgEl('text', { fill, 'text-anchor': 'start' });
  t.textContent = String(text);
  g.append(rect, t);
  return { g, rect, text: t };
}

// Place a chip's parts with its left text edge at (x, y), sized in screen pixels.
export function placeChip(chip, x, y, px, mpp) {
  const fs = px * mpp;
  const padX = fs * 0.5;
  const w = chip.text.textContent.length * ADVANCE * fs + padX * 2;
  const h = fs * 1.55;
  chip.rect.setAttribute('x', (x - padX).toFixed(1));
  chip.rect.setAttribute('y', (y - h * 0.74).toFixed(1));
  chip.rect.setAttribute('width', w.toFixed(1));
  chip.rect.setAttribute('height', h.toFixed(1));
  chip.rect.setAttribute('rx', (h * 0.5).toFixed(1));
  chip.text.setAttribute('x', x.toFixed(1));
  chip.text.setAttribute('y', y.toFixed(1));
  chip.text.setAttribute('font-size', fs.toFixed(2));
}

// A MARK IS BUILT ONCE AND MOVED, never rebuilt. The places layer holds 274 of these across every
// camera change, and re-creating the nodes each time is what made the first version stutter on a
// wheel spin. `place` writes six attributes; nothing allocates.
//
// `icon` is {viewBox, d} — a glyph in its own coordinate space, scaled into the disc. Without one
// the mark is a plain filled disc, which is what the people layer wants.
export function makeMark({ colour, icon, shape, title }) {
  const g = svgEl('g', {});

  // The halo ring. Drawn as a stroke on the disc rather than a second circle so there is one node
  // to move, and stroked in screen pixels so it stays a hairline at every zoom.
  const disc = svgEl(shape === 'square' ? 'rect' : 'circle', {
    fill: colour, stroke: HALO, 'stroke-width': '1.6',
    'vector-effect': 'non-scaling-stroke',
  });
  g.appendChild(disc);

  let glyph = null;
  if (icon) {
    // The glyph is punched out of the disc in the halo colour, not drawn in the kind's colour on
    // top of it: a dark shape on a saturated disc reads at 12 px, and a coloured shape on a
    // coloured disc does not.
    glyph = svgEl('path', { d: icon.d, fill: HALO, 'pointer-events': 'none' });
    g.appendChild(glyph);
  }

  let text = null;
  if (title) {
    const tip = svgEl('title', {});
    tip.textContent = title;
    g.appendChild(tip);
  }

  const mark = {
    g, disc, glyph, chip: null, icon,
    label(str, colour2) { mark._labelText = str; mark._labelFill = colour2 || colour; },
  };
  return mark;
}

// Put a built mark at a world-projected point, sized in SCREEN pixels.
//   sizePx   the disc's diameter (or the square's side)
//   labelPx  font size; pass 0 to hide the label
export function placeMark(mark, cx, cy, sizePx, mpp, labelPx) {
  const s = sizePx * mpp;
  if (mark.disc.tagName === 'rect') {
    mark.disc.setAttribute('x', (cx - s / 2).toFixed(1));
    mark.disc.setAttribute('y', (cy - s / 2).toFixed(1));
    mark.disc.setAttribute('width', s.toFixed(1));
    mark.disc.setAttribute('height', s.toFixed(1));
    mark.disc.setAttribute('rx', (s * 0.18).toFixed(2));
  } else {
    mark.disc.setAttribute('cx', cx.toFixed(1));
    mark.disc.setAttribute('cy', cy.toFixed(1));
    mark.disc.setAttribute('r', (s / 2).toFixed(1));
  }

  if (mark.glyph) {
    // The glyph fills ~62% of the disc, centred. A transform rather than a re-pathed `d`, so the
    // path string is parsed once for the whole layer's lifetime.
    const vb = mark.icon.viewBox || 15;
    const k = (s * 0.62) / vb;
    mark.glyph.setAttribute('transform',
      `translate(${(cx - (vb * k) / 2).toFixed(2)} ${(cy - (vb * k) / 2).toFixed(2)}) scale(${k.toFixed(4)})`);
  }

  if (mark._labelText) {
    if (!labelPx) {
      if (mark.chip) mark.chip.g.style.display = 'none';
      return;
    }
    if (!mark.chip) {
      mark.chip = makeChip(mark._labelFill, mark._labelText);
      mark.g.appendChild(mark.chip.g);
    }
    mark.chip.g.style.display = '';
    placeChip(mark.chip, cx + s * 0.8, cy + s * 0.34, labelPx, mpp);
  }
}
