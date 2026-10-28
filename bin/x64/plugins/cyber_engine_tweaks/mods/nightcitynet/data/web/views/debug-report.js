// debug-report.js — the Debug tab's Report pane: one zip of our logs, the framework logs and the game's earlier crash
// reports, every key masked by the DLL before it leaves, for a player to attach to a bug report. The DLL builds it
// (POST /api/report); this pane lists what goes in and saves what comes back. docs/design/bug-report-zip.md.
// On top, every crash with the NightCityNet version its dump recorded, each zipped alone: crash-report-list.md.
'use strict';

import { $, set } from '../core/dom.js';
import { getJSON, postBlob } from '../core/api.js';

export const MARKUP = `
    <div class="ws-pane" id="debug-pane-report" hidden>
      <div class="card grow">
        <div class="card-head">
          <span>REPORT — one zip to attach to a bug report</span>
          <span class="right" id="rep-note"></span>
          <button id="rep-refresh" type="button">refresh</button>
        </div>
        <div class="db-body">
          <div><b>Crashes</b> <span id="rep-crash-note"></span></div>
          <div id="rep-crashes"></div>
          <label><input type="checkbox" id="rep-conv"> Include conversations: every prompt and reply, your chats
            with NPCs. Helps with "an NPC said something wrong", not with crashes.</label>
          <label><input type="checkbox" id="rep-crash" checked> <span id="rep-crash-label">Include earlier crash
            reports</span></label>
          <div><button id="rep-build" class="rep-btn" type="button">Generate zipped report</button> <span id="rep-result"></span></div>
          <div class="perf-rows" id="rep-files"></div>
          <div class="hint">Game crashed? This panel went down with it: run NightCityNet-CrashReport.bat in the
            mod's NightCityNet\\ folder.</div>
        </div>
      </div>
    </div>`;

function kb(n) { return Math.ceil((Number(n) || 0) / 1024).toLocaleString() + ' KB'; }

// "0.2.0-rc1" -> [0, 2, 0]; null when there is no number to compare.
function triple(v) {
  const m = /^(\d+)\.(\d+)\.(\d+)/.exec(v || '');
  return m ? m.slice(1).map(Number) : null;
}

// True only when both versions read and the crash's is lower: a crash on an older build may already be fixed.
export function olderThan(version, installed) {
  const a = triple(version), b = triple(installed);
  if (!a || !b) return false;
  for (let i = 0; i < 3; i++) if (a[i] !== b[i]) return a[i] < b[i];
  return false;
}

// What the dump says about us: the version that ran, not loaded, or why the dump could not tell.
export function crashWhat(c) {
  if (c.version) return `NightCityNet ${c.version}`;
  if (c.linked) return 'NightCityNet (no version)';
  if (c.loaded === false && !c.why) return 'NightCityNet not loaded';
  const fallback = c.loaded === true ? 'report.txt lists NightCityNet' : c.loaded === false ? 'report.txt does not list NightCityNet' : 'no report.txt';
  return `dump unreadable (${c.why || 'no dump'}); ${fallback}`;
}

export function crashRowText(c, installed) {
  return `${c.time}   ${crashWhat(c)}` + (olderThan(c.version, installed) ? '   older than installed' : '');
}

// One line per thing the zip will hold, conversations only when ticked; then what was looked for and not found.
export function planLines(plan, { conversations, crashes }) {
  const lines = [];
  for (const f of plan.files || []) {
    if (f.private && !conversations) continue;
    lines.push(`${kb(f.size).padStart(10)}  ${f.time}  ${f.rel}  -- ${f.what}`);
  }
  if (crashes) {
    for (const c of plan.crashes || []) lines.push(`     crash  ${c.time}  ${c.name}  -- ${crashWhat(c)}`);
  }
  for (const n of plan.notFound || []) lines.push(`not found   ${n}`);
  return lines;
}

// The DLL's Built: what went in and what was masked, or why nothing was written.
export function resultLine(info, bytes) {
  if (!info) return 'no answer';
  if (!info.ok) {
    const leaks = (info.leaks || []).length ? ` (${info.leaks.join(', ')})` : '';
    return 'not written: ' + (info.why || info.error || 'refused') + leaks;
  }
  return `saved, ${(bytes / 1048576).toFixed(1)} MB: ${info.files} files; ${info.maskedValues} key(s) masked in `
       + `${info.secretFiles} file(s); your Windows user folder replaced in ${info.profileFiles}`
       + ((info.unreadable || []).length ? `; ${info.unreadable.length} could not be read` : '');
}

const R = { plan: null, building: false };

function options() { return { conversations: $('rep-conv').checked, crashes: $('rep-crash').checked }; }

function renderPlan() {
  const host = $('rep-files');
  host.textContent = '';
  if (!R.plan) return;
  for (const line of planLines(R.plan, options())) {
    const el = document.createElement('div');
    el.className = 'perf-row';
    el.textContent = line;
    host.append(el);
  }
}

export async function loadReportPlan() {
  try {
    R.plan = await getJSON('/api/report/plan');
  } catch (e) {
    R.plan = null;
    set('rep-note', 'could not read /api/report/plan: ' + e.message, 'bad');
    renderPlan();
    return;
  }
  if (!R.plan.ok) set('rep-note', R.plan.why, 'bad');
  else set('rep-note', `${(R.plan.crashes || []).length} of ${R.plan.crashTotal} crash reports are recent`);
  $('rep-crash-label').textContent = `Include earlier crash reports (${(R.plan.crashes || []).length} from the last `
                                   + `${R.plan.maxAgeDays} days)`;
  renderPlan();
  renderCrashes();
}

// One row per crash folder, newest first, each with its own zip.
function renderCrashes() {
  const host = $('rep-crashes');
  host.textContent = '';
  const all = (R.plan && R.plan.allCrashes) || [];
  set('rep-crash-note', R.plan ? `${all.length} of ${R.plan.crashTotal || 0} shown; installed: ${R.plan.installed || '?'}` : '');
  for (const c of all) {
    const row = document.createElement('div');
    row.className = 'perf-row rep-crash';
    const what = document.createElement('span');
    what.className = 'what';
    what.textContent = crashRowText(c, R.plan.installed);
    what.title = c.name;
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'rep-btn';
    btn.textContent = 'Zip';
    btn.disabled = R.building;
    btn.onclick = () => run({ crash: c.name });
    row.append(what, btn);
    host.append(row);
  }
}

// The browser's download of a blob the DLL built: one anchor, clicked, its URL freed once the save dialog is past.
export function saveFile(blob, name) {
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = name;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 60000);
}

// The DLL builds one zip at a time, so every build button waits for this one.
// Asked each time, so rows a refresh drew mid-build are covered too.
function setBuilding(on) {
  R.building = on;
  document.querySelectorAll('#debug-pane-report .rep-btn').forEach((b) => { b.disabled = on; });
}

async function run(body) {
  if (R.building) return;
  setBuilding(true);
  set('rep-result', 'building…');
  try {
    const r = await postBlob('/api/report', body);
    if (r.ok) saveFile(r.blob, r.name || 'NightCityNet-Report.zip');
    set('rep-result', resultLine(r.info, r.ok ? r.blob.size : 0), r.ok ? 'ok' : 'bad');
  } catch (e) {
    set('rep-result', 'could not reach the mod: ' + e.message, 'bad');
  } finally {
    setBuilding(false);
  }
}

export function wireReport() {
  $('rep-refresh').onclick = () => loadReportPlan();
  $('rep-build').onclick = () => run(options());
  $('rep-conv').onchange = () => renderPlan();
  $('rep-crash').onchange = () => renderPlan();
}
