// wiki.js — the player wiki at /wiki/: home, sidebar, page reader, search (docs/design/doc-wiki.md).
// Never imports openEvents: a page holding the SSE stream costs one of the browser's six connections.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON } from '../core/api.js';
import { parseHash, pageHash, searchHash, encodePath, renderPage, folderTree, PAGES, HOME } from './render.js';

const W = {
  pages: [],
  byPath: new Map(),
  searchTimer: null,
  shown: '',   // the page whose article is on screen
  nav: 0,      // bumped on every route: a slow answer for an older view must not paint over a newer one
};

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = String(text);
  return e;
}

function note(text, cls) {
  $('w-body').replaceChildren(el('div', 'wiki-note' + (cls ? ' ' + cls : ''), text));
}

const label = (p) => p.title || p.path.split('/').pop().replace(/\.md$/, '');

async function loadIndex() {
  const idx = await getJSON('../api/wiki/index');
  W.pages = idx.pages || [];
  W.byPath = new Map(W.pages.map((d) => [d.path, d]));
  $('w-count').textContent = W.pages.length ? W.pages.length + ' pages' : 'no pages';
  renderTree();
  return idx;
}

// ---- sidebar ---------------------------------------------------------------------------------

function renderTree() {
  $('w-tree').replaceChildren(treeNode(folderTree(W.pages), ''));
}

function treeNode(node, prefix) {
  const frag = document.createDocumentFragment();
  // index.md is the home page: first in the list, not a separate button.
  const first = (d) => (d.path === HOME ? 0 : 1);
  // By file name, so a numeric prefix (01-setup.md) sets the reading order.
  for (const d of node.files.slice().sort((a, b) => first(a) - first(b) || a.path.localeCompare(b.path))) {
    const a = el('a', 'wiki-file', label(d));
    a.href = pageHash(d.path);
    a.dataset.path = d.path;
    frag.append(a);
  }
  for (const name of [...node.dirs.keys()].sort()) {
    const full = prefix ? prefix + '/' + name : name;
    const det = el('details', 'wiki-dir');
    det.append(el('summary', null, name), treeNode(node.dirs.get(name), full));
    frag.append(det);
  }
  return frag;
}

function markCurrent(path) {
  for (const a of document.querySelectorAll('.wiki-file')) {
    const on = a.dataset.path === path;
    a.classList.toggle('active', on);
    if (on) {
      for (let p = a.parentElement; p && p.tagName === 'DETAILS'; p = p.parentElement) p.open = true;
      a.scrollIntoView({ block: 'nearest' });
    }
  }
}

// ---- home ------------------------------------------------------------------------------------

function renderHome() {
  if (W.byPath.has(HOME)) { renderReader(HOME, ''); return; }
  // No index.md yet: list every page so the wiki is still usable.
  W.shown = '';
  markCurrent('');
  document.title = 'NightCityNet — wiki';
  $('w-crumb').textContent = 'every page';
  const out = [];
  for (const d of W.pages.slice().sort((a, b) => a.path.localeCompare(b.path))) {
    const row = el('div', 'wiki-list-row');
    const a = el('a', null, label(d));
    a.href = pageHash(d.path);
    row.append(a, el('span', 'mono dimmer', ' ' + d.path));
    out.push(row);
  }
  $('w-body').replaceChildren(...out);
}

// ---- reader ----------------------------------------------------------------------------------

async function renderReader(path, anchor) {
  // An anchor inside the page already on screen is a scroll, not a refetch.
  if (W.shown === path && $('w-body').querySelector('.wiki-doc')) {
    const t = anchor ? document.getElementById(anchor) : null;
    if (t) t.scrollIntoView(); else $('w-body').scrollTop = 0;
    markCurrent(path);
    return;
  }
  W.shown = '';
  const seq = W.nav;
  markCurrent(path);
  const meta = W.byPath.get(path);
  $('w-crumb').replaceChildren(el('span', 'mono', path));
  if (!meta) note('There is no page at ' + path + '. It may have been renamed or removed.', 'bad');

  let text;
  try {
    const r = await fetch(PAGES + encodePath(path), { cache: 'no-store' });
    if (!r.ok) throw new Error('HTTP ' + r.status);
    text = await r.text();
  } catch (e) {
    if (seq === W.nav) note('Could not load ' + path + ': ' + e.message, 'bad');
    return;
  }
  if (seq !== W.nav) return;

  document.title = (meta ? label(meta) : path) + ' — NightCityNet wiki';
  const article = el('article', 'wiki-doc');
  // The design's one innerHTML exception (§6): marked's output, for our own wiki pages only.
  article.innerHTML = renderPage(text, { path, paths: W.pages.map((d) => d.path) });
  $('w-body').replaceChildren(article);
  W.shown = path;

  const target = anchor ? document.getElementById(anchor) : null;
  if (target) target.scrollIntoView();
  else $('w-body').scrollTop = 0;
}

// ---- search ----------------------------------------------------------------------------------

async function renderSearch(q) {
  const seq = W.nav;
  markCurrent('');
  document.title = q + ' — NightCityNet wiki';
  if ($('w-search').value !== q) $('w-search').value = q;
  $('w-crumb').textContent = 'search';
  note('searching…');
  let res;
  try {
    res = await getJSON('../api/wiki/search?q=' + encodeURIComponent(q));
  } catch (e) {
    if (seq === W.nav) note('Search failed: ' + e.message, 'bad');
    return;
  }
  if (seq !== W.nav) return;
  if (res.note) { note(res.note); return; }

  const files = res.files || [];
  const total = files.reduce((n, f) => n + f.count, 0);
  $('w-crumb').textContent = `${total} match${total === 1 ? '' : 'es'} on ${files.length} page${files.length === 1 ? '' : 's'}` +
    (res.truncated ? ' — list cut short, narrow the search' : '');
  if (!files.length) { note('No page mentions “' + q + '”.'); return; }

  const out = [];
  for (const f of files) {
    const box = el('section', 'wiki-hit');
    const meta = W.byPath.get(f.path);
    const a = el('a', 'wiki-hit-title', meta ? label(meta) : (f.title || f.path));
    a.href = pageHash(f.path);
    box.append(a, el('span', 'mono dimmer', ' ' + f.path + ' · ' + f.count));
    for (const ln of f.lines) {
      const row = el('div', 'wiki-hit-line');
      row.append(el('span', 'wiki-hit-n', ln.line), highlight(ln.text, q));
      box.append(row);
    }
    out.push(box);
  }
  $('w-body').replaceChildren(...out);
  $('w-body').scrollTop = 0;
}

// ASCII-only folding, like the server's: toLowerCase() can change a string's length and shift every index.
const lowerAscii = (s) => s.replace(/[A-Z]/g, (c) => c.toLowerCase());

// A line of a file, never markup: the match is wrapped by splitting text nodes.
function highlight(text, q) {
  const span = el('span', 'wiki-hit-text');
  const lower = lowerAscii(text);
  const needle = lowerAscii(q.trim());
  let i = 0;
  for (let at = lower.indexOf(needle); needle && at >= 0; at = lower.indexOf(needle, i)) {
    span.append(document.createTextNode(text.slice(i, at)), el('mark', null, text.slice(at, at + needle.length)));
    i = at + needle.length;
  }
  span.append(document.createTextNode(text.slice(i)));
  return span;
}

// ---- routing ---------------------------------------------------------------------------------

function route() {
  W.nav++;
  const r = parseHash(location.hash);
  if (r.view === 'page') renderReader(r.path, r.anchor);
  else if (r.view === 'search') { W.shown = ''; renderSearch(r.q); }
  else renderHome();
}

$('w-search').addEventListener('input', () => {
  clearTimeout(W.searchTimer);
  const q = $('w-search').value.trim();
  W.searchTimer = setTimeout(() => { if (q.length >= 2) location.hash = searchHash(q); }, 300);
});
$('w-search').addEventListener('keydown', (e) => {
  if (e.key === 'Enter') { clearTimeout(W.searchTimer); const q = $('w-search').value.trim(); if (q) location.hash = searchHash(q); }
  if (e.key === 'Escape') $('w-search').blur();
});
document.addEventListener('keydown', (e) => {
  if (e.key === '/' && document.activeElement !== $('w-search') && !(e.target instanceof HTMLInputElement)) {
    e.preventDefault();
    $('w-search').focus();
  }
});
window.addEventListener('hashchange', route);

(async () => {
  try {
    const idx = await loadIndex();
    if (idx.note && !W.pages.length) {
      note('The wiki has no pages yet (' + idx.note + ').', 'bad');
      return;
    }
  } catch (e) {
    note('Could not reach the mod: ' + e.message, 'bad');
    return;
  }
  route();
})();
