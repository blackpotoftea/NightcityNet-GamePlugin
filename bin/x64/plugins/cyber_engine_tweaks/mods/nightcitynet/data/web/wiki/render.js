// render.js — the player wiki's pure half (routes, links, heading ids, markdown -> HTML).
// No DOM, so web/tests/test_wiki_page.mjs runs it under node. docs/design/doc-wiki.md §5.
'use strict';

import * as markedLib from '../vendor/marked.esm.js';

// Where the server mounts web.wiki_dir, relative to /wiki/.
export const PAGES = '../wiki-pages/';
export const HOME = 'index.md';

// The address: '' home, '#/<path>[#anchor]' a page, '#?q=<text>' a search.
export function parseHash(hash) {
  const h = String(hash || '').replace(/^#/, '');
  if (h.startsWith('?q=')) return { view: 'search', q: safeDecode(h.slice(3)) };
  if (h.startsWith('/') && h.length > 1) {
    const rest = h.slice(1);
    const at = rest.indexOf('#');
    const path = (at < 0 ? rest : rest.slice(0, at)).split('/').map(safeDecode).join('/');
    return { view: 'page', path, anchor: at < 0 ? '' : safeDecode(rest.slice(at + 1)) };
  }
  return { view: 'home' };
}

export function encodePath(path) {
  return String(path).split('/').map(encodeURIComponent).join('/');
}

export function pageHash(path, anchor) {
  return '#/' + encodePath(path) + (anchor ? '#' + encodeURIComponent(anchor) : '');
}

export function searchHash(q) { return '#?q=' + encodeURIComponent(q); }

function safeDecode(s) {
  try { return decodeURIComponent(s); } catch (e) { return s; }
}

// What a link in `fromPath` points at: a page, a file in the wiki (an image), a site, or somewhere
// this page cannot serve.
export function classifyHref(fromPath, href) {
  const raw = String(href || '');
  // A loopback URL is the panel itself: a link to it is one more /api/events stream (hazard 10).
  if (/^(https?:)?\/\/(127\.0\.0\.1|localhost|\[::1\])([:/]|$)/i.test(raw)) return { kind: 'outside', path: raw };
  if (/^(https?:|mailto:|\/\/)/i.test(raw)) return { kind: 'external', href: raw };
  if (/^[a-z][a-z0-9+.-]*:/i.test(raw)) return { kind: 'outside', path: raw };   // javascript:, file:, ...
  const hashAt = raw.indexOf('#');
  const target = (hashAt < 0 ? raw : raw.slice(0, hashAt)).split('?')[0];
  const anchor = hashAt < 0 ? '' : safeDecode(raw.slice(hashAt + 1));
  if (!target) return { kind: 'page', path: fromPath, anchor };
  if (target.startsWith('/')) return { kind: 'outside', path: target };

  const parts = String(fromPath).split('/').slice(0, -1);
  let above = 0;
  for (const seg of safeDecode(target).split('/')) {
    if (seg === '' || seg === '.') continue;
    if (seg === '..') { if (parts.length) parts.pop(); else above++; continue; }
    parts.push(seg);
  }
  const path = parts.join('/');
  if (above) return { kind: 'outside', path: '../'.repeat(above) + path };
  if (target.endsWith('/') || !path) return { kind: 'outside', path: path + '/' };
  if (/\.md$/i.test(path)) return { kind: 'page', path, anchor };
  return { kind: 'file', path };
}

// GitHub's heading slug, so an anchor written in an editor's preview lands here too.
export function slugify(text) {
  return String(text).toLowerCase().trim()
    .replace(/[^\p{L}\p{N}\s_-]/gu, '')
    .replace(/\s/g, '-');
}

// `[[name]]` / `[[name|text]]` -> the page whose file stem or path is `name`, case-insensitive.
export function findWikiTarget(name, paths) {
  const n = String(name).trim().toLowerCase().replace(/\.md$/, '');
  for (const p of paths) {
    const lp = p.toLowerCase().replace(/\.md$/, '');
    if (lp === n || lp.endsWith('/' + n)) return p;
  }
  return null;
}

export function escapeHtml(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

const WIKILINK = /^\[\[([^\]|\n]+)(?:\|([^\]\n]+))?\]\]/;

// The page's one innerHTML source (design §6): our own wiki pages. `paths` marks dead links and resolves [[x]].
export function renderPage(markdown, { path, paths = [] } = {}) {
  const known = new Set(paths);
  const seen = new Map();
  const md = new markedLib.Marked({ gfm: true });
  md.use({
    extensions: [{
      name: 'wikilink',
      level: 'inline',
      start(src) { const i = src.indexOf('[['); return i < 0 ? undefined : i; },
      tokenizer(src) {
        const m = WIKILINK.exec(src);
        if (m) return { type: 'wikilink', raw: m[0], target: m[1].trim(), text: (m[2] || m[1]).trim() };
        return undefined;
      },
      renderer(tok) {
        const hit = findWikiTarget(tok.target, paths);
        if (hit) return `<a href="${escapeHtml(pageHash(hit))}">${escapeHtml(tok.text)}</a>`;
        return `<span class="dead" title="no page named ${escapeHtml(tok.target)}">${escapeHtml(tok.text)}</span>`;
      },
    }],
    renderer: {
      heading({ tokens, depth }) {
        // Slug the heading's visible text, as GitHub does: link targets and markup are not part of it.
        const plain = this.parser.parseInline(tokens, new markedLib.TextRenderer())
          .replace(/&(amp|lt|gt|quot|#39);/g, (m, e) => ({ amp: '&', lt: '<', gt: '>', quot: '"', '#39': "'" })[e]);
        const base = slugify(plain);
        const n = seen.get(base) || 0;
        seen.set(base, n + 1);
        const id = n ? `${base}-${n}` : base;
        return `<h${depth} id="${escapeHtml(id)}">${this.parser.parseInline(tokens)}</h${depth}>\n`;
      },
      link({ href, title, tokens }) {
        const inner = this.parser.parseInline(tokens);
        const t = title ? ` title="${escapeHtml(title)}"` : '';
        const c = classifyHref(path, href);
        if (c.kind === 'external') return `<a href="${escapeHtml(c.href)}"${t} target="_blank" rel="noopener">${inner}</a>`;
        if (c.kind === 'file') return `<a href="${PAGES}${escapeHtml(encodePath(c.path))}"${t} target="_blank" rel="noopener">${inner}</a>`;
        if (c.kind === 'outside') return `<span class="outside" title="outside the wiki: ${escapeHtml(c.path)}">${inner}</span>`;
        const dead = known.size && !known.has(c.path) ? ' class="dead"' : '';
        return `<a href="${escapeHtml(pageHash(c.path, c.anchor))}"${t}${dead}>${inner}</a>`;
      },
      image({ href, title, text }) {
        const c = classifyHref(path, href);
        const t = title ? ` title="${escapeHtml(title)}"` : '';
        if (c.kind === 'external') return `<img src="${escapeHtml(c.href)}" alt="${escapeHtml(text)}"${t}>`;
        if (c.kind === 'file') return `<img src="${PAGES}${escapeHtml(encodePath(c.path))}" alt="${escapeHtml(text)}"${t}>`;
        return `<span class="outside">${escapeHtml(text)}</span>`;
      },
    },
  });
  return md.parse(String(markdown));
}

// Folder tree for the sidebar: { files: [page], dirs: Map<name, tree> }.
export function folderTree(pages) {
  const root = { files: [], dirs: new Map() };
  for (const d of pages) {
    let node = root;
    for (const seg of (d.folder ? d.folder.split('/') : [])) {
      if (!node.dirs.has(seg)) node.dirs.set(seg, { files: [], dirs: new Map() });
      node = node.dirs.get(seg);
    }
    node.files.push(d);
  }
  return root;
}
