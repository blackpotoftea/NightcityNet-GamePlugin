// prompts.js — the prompt templates, readable in the panel.
//
// WHY THIS TAB. data/templates/ is 38 files and ~2,900 lines and it is the voice of the whole mod,
// but reading one means alt-tabbing to an editor and finding the DEPLOYED copy rather than the repo
// one. The panel is already open while you play. Design: docs/design/prompt-editor.md.
//
// READ FIRST, EDIT ON PURPOSE. The editor is mounted readOnly:'nocursor' and only becomes typeable
// when EDIT is pressed, so browsing cannot change a prompt by accident. A save is PARSED by the real
// inja before any file is touched, and a refusal leaves the template on disk byte-identical — see
// TemplateApi.h. The right-hand card renders the open file on a recorded turn (prompts-preview.js).
//
// CODEMIRROR IS A GLOBAL, not an import: vendor/codemirror.js is a classic script, loaded by
// index.html before this module. If it failed to load we say so in the pane rather than throwing —
// a missing vendor file must look like a missing vendor file, not like a dead tab.
'use strict';

import { $ } from '../core/dom.js';
import { getJSON, postJSON } from '../core/api.js';
import * as preview from './prompts-preview.js';
import { treeOf, shownCount, namesIn } from './prompts-list.js';

// #pr-host and #pr-msg are TWO SIBLINGS, never one element. CodeMirror owns #pr-host from the moment
// it is built (it appends its wrapper into it), so writing a message into that element DELETES THE
// EDITOR while the `cm` handle stays non-null pointing at a detached instance — after which every
// later file "loads" into nothing while the header updates, which reads as a dead server and
// survives until the page is reloaded. So the two are swapped instead. say() / showEditor() below.
export const MARKUP = `
    <div class="pr-wrap">
      <div class="card side pr-list">
        <div class="card-head"><span>TEMPLATES</span><span class="right" id="pr-count"></span></div>
        <input id="pr-filter" type="search" placeholder="filter templates…" autocomplete="off">
        <label class="pr-intext"><input id="pr-intext" type="checkbox"> search inside the files</label>
        <div class="db-body" id="pr-files"></div>
      </div>
      <div class="card grow pr-edit">
        <div class="card-head">
          <span id="pr-name">—</span>
          <button class="npc-edit" id="pr-edit" type="button" hidden>EDIT</button>
          <span class="right" id="pr-meta"></span>
        </div>
        <div class="pr-bar" id="pr-bar" hidden>
          <button class="npc-btn-save" id="pr-save" type="button">SAVE</button>
          <button class="npc-btn-cancel" id="pr-cancel" type="button">CANCEL</button>
          <span class="npc-edit-status" id="pr-status"></span>
          <span class="npc-edit-where" id="pr-where"></span>
        </div>
        <div class="pr-lint" id="pr-lint" hidden></div>
        <div class="pr-host" id="pr-host"></div>
        <div class="pr-msg dim" id="pr-msg" hidden></div>
      </div>` + preview.MARKUP + `
    </div>`;

let cm = null;          // the CodeMirror instance, made on first successful load
let current = null;     // name of the template on screen
let loaded = false;     // has the list been fetched once
let lint = null;        // name -> {ok, error} from /api/templates/check, or null before it answers
let editing = false;    // is the buffer dirty and unsaved? decides whether a reload may clobber it
let listDir = '';       // the directory the server is serving, for the "saves to ..." line
let filter = '';        // what is typed in the search box
let listData = null;    // the last /api/templates answer, so filtering re-renders without a fetch
const openFolders = new Set();   // folder paths opened by a click; closed by default
let loadedSource = '';  // the text as it came off disk, so "has anything been typed" is answerable
let inText = false;     // is the box searching file contents rather than names
let hits = null;        // the last /api/templates/search answer while inText
let searchSeq = 0;      // the late search answer loses
let searchTimer = 0;

export function wire() {
  $('pr-filter').oninput = (e) => { filter = e.target.value; inText ? searchSoon() : renderList(listData); };
  $('pr-intext').onchange = (e) => { inText = e.target.checked; hits = null; inText ? searchSoon() : renderList(listData); };
  $('pr-edit').onclick   = () => startEdit();
  $('pr-cancel').onclick = () => { editing = false; open(current); };
  $('pr-save').onclick   = () => save();
  // Ctrl+S saves an edit instead of asking the browser to save the panel page.
  document.addEventListener('keydown', (e) => {
    // offsetParent is null while another tab hides this one; a disabled SAVE means one is in flight.
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 's' && editing && $('pr-bar').offsetParent) {
      e.preventDefault();
      if (!$('pr-save').disabled) save();
    }
  });
  window.addEventListener('beforeunload', (e) => {
    if (editDirty()) { e.preventDefault(); e.returnValue = ''; }
  });
  preview.wirePreview({
    current: () => current,
    saved: () => loadedSource,
    buffer: () => (cm ? cm.getValue() : loadedSource),
    canLoad: () => editing && !!cm,
    load: (text) => { cm.setValue(text); cm.focus(); },
  });
}

function searchSoon() {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(search, 250);
}

async function search() {
  const q = filter.trim();
  const mine = ++searchSeq;
  let r;
  try {
    r = await getJSON('api/templates/search?q=' + encodeURIComponent(q));
  } catch (e) {
    r = { hits: [], note: 'search failed: ' + ((e && e.message) || e) };
  }
  if (mine !== searchSeq || !inText) return;
  hits = r;
  renderHits();
}

// One row per matching line; a click opens the file at it.
function renderHits() {
  const host = $('pr-files');
  host.textContent = '';
  const list = (hits && hits.hits) || [];
  $('pr-count').textContent = list.length ? list.length + (hits.capped ? '+ hits' : ' hits') : '';
  $('pr-count').classList.remove('bad');
  if (!list.length) {
    const p = document.createElement('div');
    p.className = 'dim';
    p.textContent = (hits && hits.note) || 'nothing contains “' + filter.trim() + '”';
    host.append(p);
    return;
  }
  for (const h of list) {
    const row = document.createElement('button');
    row.type = 'button';
    row.className = 'pr-file pr-hit';
    row.dataset.name = h.name;
    const n = document.createElement('span');
    n.className = 'pr-file-name';
    n.textContent = h.name + ':' + h.line;
    const t = document.createElement('span');
    t.className = 'pr-hit-text';
    t.textContent = (h.text || '').trim();
    row.append(n, t);
    row.onclick = () => { if (!blockedByEdit()) open(h.name, h.line); };
    host.append(row);
  }
  markActive();
}

// ---------------------------------------------------------------------------------------------
// editing
// ---------------------------------------------------------------------------------------------

// IN PLACE, like the NPC sheet: the same CodeMirror the read view uses simply stops being readOnly.
// Swapping in a second editor would mean two configurations of the mode to keep in step.
// Unsaved typing, measured against the text as loaded -- retyping the original counts as clean,
// because the question is whether anything would be LOST.
function editDirty() {
  return editing && cm && cm.getValue() !== loadedSource;
}

// The one way out of edit mode that was unguarded. A refused save keeps the buffer and CANCEL is
// deliberate; clicking the next template in the list quietly threw the edit away.
function blockedByEdit() {
  if (!editDirty()) return false;
  $('pr-status').textContent = 'unsaved changes — save or cancel first';
  $('pr-status').classList.add('bad');
  return true;
}

function startEdit() {
  const ed = editor();
  if (!ed || !current) return;
  editing = true;
  ed.setOption('readOnly', false);
  ed.getWrapperElement().classList.add('editing');
  $('pr-edit').hidden = true;
  $('pr-bar').hidden  = false;
  $('pr-status').textContent = '';
  $('pr-status').classList.remove('bad');
  // Said before they type, not after they press save: this is the copy the GAME loads, and on a
  // deployed install it is not the one in git.
  $('pr-where').textContent = 'saves to ' + (listDir || 'data/templates') +
                              ' — parsed first, live on the next turn, the old copy kept in HISTORY;' +
                              ' a deploy replaces the file';
  ed.focus();
}

async function save() {
  const ed = editor();
  if (!ed || !current) return;
  $('pr-save').disabled = true; $('pr-cancel').disabled = true;
  $('pr-status').textContent = 'parsing and saving…';
  $('pr-status').classList.remove('bad');

  let r;
  try {
    r = await postJSON('api/template', { name: current, source: ed.getValue() });
  } catch (e) {
    r = { ok: false, error: String((e && e.message) || e) };
  }
  $('pr-save').disabled = false; $('pr-cancel').disabled = false;

  if (r && r.ok) {
    editing = false;
    await loadPrompts();     // re-lists, re-lints, re-reads the open file, and so re-runs the preview
    return;
  }
  // KEEP THE BUFFER. A refusal is the one moment there is unsaved text in the editor, and the
  // server has already left the file untouched -- re-reading it here would throw the edit away to
  // show an error about it.
  $('pr-status').textContent = (r && r.error) || 'the save was refused';
  $('pr-status').classList.add('bad');
}

// ---------------------------------------------------------------------------------------------
// the list
// ---------------------------------------------------------------------------------------------

function ago(epochSec) {
  if (!epochSec) return '';
  const s = Math.max(0, Math.floor(Date.now() / 1000 - epochSec));
  if (s < 90) return 'just now';
  const m = Math.floor(s / 60);
  if (m < 90) return m + 'm ago';
  const h = Math.floor(m / 60);
  if (h < 48) return h + 'h ago';
  return Math.floor(h / 24) + 'd ago';
}

// The count line, composed from state in ONE place.
//
// It used to be built by READING #pr-count back and appending to it, which worked only while the
// number never changed for a second reason. With a filter it has two -- how many match, and how
// many are broken -- and reading the DOM to write the DOM loses whichever ran first.
function renderCount(shown, total) {
  const el = $('pr-count');
  const broken = lint ? Object.values(lint).filter((f) => f.ok === false).length : 0;
  let text = total ? (shown === total ? total + ' files' : shown + '/' + total) : '';
  if (broken) text += ' · ' + broken + ' broken';
  el.textContent = text;
  el.classList.toggle('bad', broken > 0);
}

function renderList(data) {
  listData = data || listData;
  if (inText) { if (hits) renderHits(); return; }
  const host = $('pr-files');
  host.textContent = '';
  const all = (listData && listData.files) || [];
  const q = filter.trim().toLowerCase();
  const tree = treeOf(all, q);
  const shown = shownCount(tree);
  renderCount(shown, all.length);

  if (!shown) {
    const p = document.createElement('div');
    p.className = 'dim';
    // Three different silences, and they must not read alike: nothing matched what you typed, the
    // server has not been configured, or the directory really is empty.
    p.textContent = all.length ? 'nothing matches “' + filter.trim() + '”'
                               : ((listData && listData.note) || 'no templates');
    host.append(p);
    return;
  }

  // The folder as it is on disk: every folder a row that opens, the same everywhere (§4.8).
  const draw = (node, depth) => {
    for (const d of node.folders) {
      const names = namesIn(d);
      // A filter shows its matches without a click.
      const isOpen = !!q || openFolders.has(d.path);
      const row = document.createElement('button');
      row.type = 'button';
      row.className = 'pr-file pr-folder';
      row.style.paddingLeft = (8 + depth * 14) + 'px';
      row.dataset.pieces = names.join('\n');
      const n = document.createElement('span');
      n.className = 'pr-file-name';
      n.textContent = (isOpen ? '▾ ' : '▸ ') + d.path.slice(d.path.lastIndexOf('/') + 1) + '/';
      const b = document.createElement('span');
      b.className = 'pr-file-meta';
      b.textContent = String(names.length);
      row.append(n, b);
      row.onclick = () => { if (openFolders.has(d.path)) openFolders.delete(d.path); else openFolders.add(d.path); renderList(); };
      host.append(row);
      if (isOpen) draw(d, depth + 1);
    }
    for (const f of node.files) host.append(fileRow(f, f.name.slice(f.name.lastIndexOf('/') + 1), depth));
  };
  draw(tree, 0);
  markActive();
  markLint();
}

function fileRow(f, label, depth = 0) {
  const row = document.createElement('button');
  row.type = 'button';
  row.className = 'pr-file';
  if (depth) row.style.paddingLeft = (8 + depth * 14) + 'px';
  row.dataset.name = f.name;

  const n = document.createElement('span');
  n.className = 'pr-file-name';
  n.textContent = label;
  if (f.inDialogue === false) row.classList.add('pr-unreached');
  const b = document.createElement('span');
  b.className = 'pr-file-meta';
  b.textContent = Math.max(1, Math.round((f.bytes || 0) / 1024)) + 'K';
  // WHEN it was last touched, which is the question the deployed copy raises: these files
  // hot-reload, so "what did I change last session" is answered here or nowhere.
  if (f.mtime) n.title = f.name + ' — edited ' + ago(f.mtime);
  row.append(n, b);

  row.onclick = () => { if (!blockedByEdit()) open(f.name); };
  return row;
}

// ---------------------------------------------------------------------------------------------
// the linter
// ---------------------------------------------------------------------------------------------

// Paints what /api/templates/check said onto rows that already exist. Separate from renderList
// because the two answers arrive independently: the list draws immediately and the verdict lands
// when it lands, rather than the tab waiting on a sweep of 38 files to show anything.
function markLint() {
  for (const el of document.querySelectorAll('.pr-file')) {
    const v = lint && lint[el.dataset.name];
    // THREE STATES, not two. Before the check answers, `lint` is null and a row must not be
    // marked good -- "not checked yet" and "checked and fine" are different claims, and painting
    // the first as the second is how a linter starts lying about files it never read.
    el.classList.toggle('broken', !!(v && v.ok === false));
  }
  // A closed folder still shows a broken piece inside it.
  for (const el of document.querySelectorAll('.pr-folder')) {
    const names = (el.dataset.pieces || '').split('\n');
    el.classList.toggle('broken', !!lint && names.some((n) => lint[n] && lint[n].ok === false));
  }
}

function renderLintBanner(name) {
  const el = $('pr-lint');
  const v = lint && lint[name];
  if (!v || v.ok !== false) { el.hidden = true; el.textContent = ''; return; }
  el.hidden = false;
  el.textContent = v.error || 'this template does not parse';
}

function markActive() {
  for (const el of document.querySelectorAll('.pr-file')) {
    el.classList.toggle('active', el.dataset.name === current);
  }
}

// ---------------------------------------------------------------------------------------------
// the editor
// ---------------------------------------------------------------------------------------------

function editor() {
  if (cm) return cm;
  if (typeof CodeMirror !== 'function') return null;
  cm = CodeMirror($('pr-host'), {
    value: '',
    mode: 'inja',
    lineNumbers: true,
    lineWrapping: true,        // these files are prose; a horizontal scrollbar would be the wrong shape
    readOnly: 'nocursor',      // no caret at all, so it cannot look editable when it is not
    viewportMargin: 40,
  });
  // Bound once at construction, not per edit: re-adding it on every EDIT would stack handlers and
  // the same line would be marked and unmarked N times per keystroke.
  cm.on('change', () => { if (editing) preview.onEdit(); });
  return cm;
}

// Show a message INSTEAD of the editor, without touching the editor's element.
function say(msg) {
  $('pr-msg').textContent = msg;
  $('pr-msg').hidden = false;
  $('pr-host').hidden = true;
}

// ...and put it back. Called before every successful render; CM measures nothing while display:none,
// so the caller's refresh() has to happen AFTER this.
function showEditor() {
  $('pr-msg').hidden = true;
  $('pr-host').hidden = false;
}

// `line` (1-based, optional) scrolls to and selects that line: a search hit.
async function open(name, line) {
  if (!name) return;
  current = name;
  // Its folders open once, as a click would, so a click can still close them.
  for (let i = name.indexOf('/'); i > 0; i = name.indexOf('/', i + 1)) openFolders.add(name.slice(0, i));
  // OPENING ANYTHING LEAVES EDIT MODE. Cancel and clicking another file both come through here, so
  // the readOnly flag and the bar are reset in ONE place rather than at each call site -- missing it
  // at one of them would leave a typeable editor with no save button anywhere on screen.
  editing = false;
  $('pr-bar').hidden = true;
  $('pr-status').textContent = '';
  $('pr-status').classList.remove('bad');
  if (cm) {
    cm.setOption('readOnly', 'nocursor');
    cm.getWrapperElement().classList.remove('editing');
  }
  markActive();
  renderLintBanner(name);
  $('pr-name').textContent = name;
  $('pr-meta').textContent = '';

  let data;
  try {
    data = await getJSON('api/template?name=' + encodeURIComponent(name));
  } catch (e) {
    // api.js keeps the server's own sentence, so a 400 ("not a template name") and a 404 ("no such
    // template") stay different messages here.
    if (current !== name) return;   // a later click already owns the pane; see below
    $('pr-edit').hidden = true;
    say('could not read ' + name + ': ' + ((e && e.message) || e));
    loadedSource = '';
    preview.onOpen(name);
    return;
  }

  // THE LATE ANSWER LOSES -- the same rule openNpc follows in views/npcs.js, for the same reason.
  // Two quick clicks whose replies land out of order would otherwise leave the header naming the
  // file you asked for second and the editor holding the first one's text.
  if (current !== name) return;

  const ed = editor();
  if (!ed) {
    say('CodeMirror did not load — check that web/vendor/codemirror.js was deployed');
    return;
  }
  showEditor();
  loadedSource = data.source || '';
  ed.setValue(loadedSource);
  // Every load, not only a new name: CANCEL, a save and a tab revisit all reset the buffer through here.
  // After loadedSource: the preview reads the file's own condition off it.
  preview.onOpen(name);
  // AFTER showEditor(): CM measures nothing while its host is display:none, so a refresh before the
  // swap would size the document against a zero-height box and leave the gutter misaligned.
  ed.refresh();
  ed.scrollTo(0, 0);
  if (line > 0 && line <= ed.lineCount()) {
    ed.setSelection({ line: line - 1, ch: 0 }, { line: line - 1, ch: ed.getLine(line - 1).length });
    ed.scrollIntoView({ line: line - 1, ch: 0 }, 120);
  }
  const lines = ed.lineCount();
  $('pr-meta').textContent = lines + ' lines · ' + Math.round((data.bytes || 0) / 1024) + ' KB';
  $('pr-edit').hidden = false;
}

// ---------------------------------------------------------------------------------------------
// entry point (app.js calls this when the tab is opened)
// ---------------------------------------------------------------------------------------------

// Asks the DLL to parse every template with the REAL inja -- never a check written in JavaScript,
// which would be a second opinion about the syntax the engine decides.
//
// This matters with no editing on the tab, because a broken .tpl reaches nobody as an error:
// RenderSystem catches the throw and returns a name-only stub, which reads in play as an NPC with
// amnesia. ctest gates the REPO copy; the game loads the DEPLOYED one, and editing that is the
// supported workflow because the files hot-reload.
async function checkAll() {
  let r;
  try {
    r = await getJSON('api/templates/check');
  } catch (e) {
    // Leave `lint` null: unmarked means UNCHECKED, and a failed check must not paint 38 rows green.
    // SAY SO. Leaving the tab silent makes a 500 from the sweep look identical to "it has not
    // answered yet", on a tab whose whole premise is that unmarked means unchecked.
    console.warn('[prompts] template lint failed, rows left unchecked:', (e && e.message) || e);
    lint = null;
    markLint();
    return;
  }
  lint = {};
  for (const f of r.files || []) lint[f.name] = f;

  // The count is composed from state, and `lint` has just changed -- so ask for it again rather
  // than editing the string that is already on screen.
  const all = (listData && listData.files) || [];
  const q = filter.trim().toLowerCase();
  if (!inText) renderCount(q ? all.filter((f) => f.name.toLowerCase().includes(q)).length : all.length, all.length);
  markLint();
  if (current) renderLintBanner(current);
}

export async function loadPrompts() {
  // Refresh on every open: the mod's own hot-reload means these files change under us, and a
  // directory scan of 38 entries is not worth a poller.
  let data = null;
  try {
    data = await getJSON('api/templates');
  } catch (e) {
    $('pr-count').textContent = '';
    say('could not list templates: ' + ((e && e.message) || e));
    return;
  }
  listDir = (data && data.dir) || '';
  renderList(data);
  checkAll();      // not awaited: the list is already on screen, the verdict decorates it

  if (!loaded) {
    loaded = true;
    // Open the one everybody wants first. Fall back to whatever is first alphabetically so this
    // still shows something if system.tpl is ever renamed.
    const names = (data.files || []).map((f) => f.name);
    const first = names.includes('system.tpl') ? 'system.tpl' : names[0];
    if (first) { await open(first); return; }
    say('no templates to show');
  } else if (current && !editing) {
    // Re-read the open file too: it may have been edited on disk since the tab was last looked at.
    // NOT while editing: leaving the tab and coming back would otherwise silently discard the buffer.
    await open(current);
  }
}
