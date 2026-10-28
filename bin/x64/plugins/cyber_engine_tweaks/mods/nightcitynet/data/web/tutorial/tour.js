// tour.js — the panel tour: a spotlight on each part of the panel, after the tutorial's last page and
// from the rail's TOUR button. The stops are TOUR in steps.js; Driver.js draws them (web/vendor/README.md).
'use strict';

// A namespace import: check_js.ps1 skips vendor/, so it cannot verify a named one.
import * as Driver from '../vendor/driver.esm.js';
import { TOUR } from './steps.js';

export function startTour() {
  // A stop whose element is not on screen is dropped rather than shown pointing at nothing.
  const steps = TOUR.filter((s) => document.querySelector(s.element))
    .map((s) => ({ element: s.element, popover: { title: s.title, description: s.text } }));
  if (!steps.length) return;
  Driver.driver({ showProgress: true, popoverClass: 'ncn-tour', steps }).drive();
}
