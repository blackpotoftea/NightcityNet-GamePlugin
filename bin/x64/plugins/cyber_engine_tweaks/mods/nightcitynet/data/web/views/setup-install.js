// setup-install.js - the setup screen's Install card: which of the release zip's files did not land, from
// /api/install (native/src/core/InstallCheck.h). Shown only when there is something wrong; it never gates the panel,
// because a missing ggml-cuda.dll must not lock anybody out. docs/design/install-check.md §3.
'use strict';

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
}

// Only a problem is shown. No manifest is a dev deploy, not a fault; its note is in the brain log.
export function installNeedsCard(install) {
  return !!(install && Array.isArray(install.problems) && install.problems.length);
}

export function installSection(install) {
  const s = el('section', 'setup-section');
  const head = el('div', 'setup-section-head');
  const n = install.problems.length;
  head.append(el('span', 'setup-section-title', '00 · Install'),
              el('span', 'pill bad', n + (n === 1 ? ' problem' : ' problems')));
  const body = el('div', 'setup-section-body');
  // One fix per kind of problem: a shipped file gone is a reinstall, a file we never shipped is the player's to
  // remove. Each distinct fix is said once, above the rows it covers, in the order the rows came.
  const groups = new Map();
  for (const p of install.problems) {
    const fix = p.fix || 'Reinstall the whole NightCityNet zip.';
    if (!groups.has(fix)) groups.set(fix, []);
    groups.get(fix).push(p);
  }
  for (const [fix, rows] of groups) {
    body.append(el('p', 'setup-why', fix));
    const list = el('ul', 'setup-install-list');
    for (const p of rows) {
      const li = el('li');
      li.append(el('code', null, p.path), document.createTextNode(' ' + p.why + ' - ' + (p.costs || '')));
      list.append(li);
    }
    body.append(list);
  }
  s.append(head, body);
  return s;
}
