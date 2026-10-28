// map-state.js — the camera and the projection, owned by neither half of the map.
//
// map.js draws the city and map-pins.js draws what is standing in it. Both need M and the
// world->SVG transform, and if either owned them the two modules would import each other. A cycle
// is legal in ES modules and works right up until somebody reads a binding at module-eval time, at
// which point it fails in a way that reads as "the map is blank". Cheaper to not have one.
'use strict';

export const M = {
  meta: null, svg: null, pins: null, police: null, drive: null,
  view: null,        // current viewBox {x,y,w,h}
  follow: true,
  loading: false,
  loadingPromise: null,   // the in-flight basemap load, so a second caller can await the first
  lastMpp: 0,             // the zoom applyView last sized for; a pan does not change it
  cast: null,        // castIndex() over /api/npcs: the names the feed cannot know
  // The NEARBY search. Lives here, not in either half: map.js owns the box and map-pins.js owns the
  // list, and the two must not import each other. LIST ONLY, never the pins -- a map that quietly
  // stops drawing people because a search box has text in it is a map that lies.
  near: '',
  // Does the people layer draw. Here rather than in map-pins.js because the button that flips it
  // lives in map.js and the two halves must not import each other (see the cycle note above).
  showNpcs: true,
};

// world -> svg. Mirrors render_map_svg.py's sx/sy exactly: SVG Y grows down, the world's north.
export const wx2sx = (x) => x - M.meta.x0;
export const wy2sy = (y) => M.meta.y1 - y;

// Set by app.js to map-pins.renderWorld. The camera half calls this after it moves; it must not
// import the pins half to do so (see the cycle note above).
export function redraw() { M.redraw && M.redraw(); }
