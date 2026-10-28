// db-persons.js — the database viewer's persisted_npcs rows get RENAME, CLEAR and DELETE.
// The rules and the refusals are the server's: docs/design/stored-name-repair.md §3.
import { getJSON, postJSON } from '../core/api.js';

export const TABLE = 'persisted_npcs';

// npcId -> owner ("authored" | "cast" | ""), off /api/npc/names. Empty on a failed read: the server
// refuses a write on an owned name anyway, so a missing owner can only show an enabled button.
export async function loadOwners() {
  try {
    const r = await getJSON('api/npc/names');
    return new Map(((r && r.ok && r.names) || []).map((n) => [n.npcId, n.owner || '']));
  } catch (e) {
    console.warn('[db-persons] owners not read: ' + ((e && e.message) || e));
    return new Map();
  }
}

function btn(label, title) {
  const b = document.createElement('button');
  b.className = 'vbtn';
  b.type = 'button';
  b.textContent = label;
  if (title) b.title = title;
  return b;
}

// RENAME, CLEAR and DELETE for one row, painted into `host`. `changed()` runs after a write landed.
export function renderPersonActions(host, row, { changed = () => {} } = {}) {
  host.textContent = '';
  const said = document.createElement('span');
  said.className = 'mem-confirm';
  const locked = row.owner ? `the game's name (${row.owner}) — edit data/characters/` : '';
  const rename = btn('RENAME', locked || 'what this person is called, in this save');
  const clear  = btn('CLEAR', locked || 'forget the stored name; the next ask names them again');
  // Not locked by an owner: a sheet's person comes back named from the sheet. Locked while carried.
  const del = btn('DELETE', row.carried ? 'carried with V — release them first'
                                        : 'delete the whole stored row: name, face, sheet, voice. Memories stay');
  const unlock = () => {
    rename.disabled = clear.disabled = !!row.owner;
    del.disabled = !!row.carried;
  };
  unlock();

  const send = async (body) => {
    rename.disabled = clear.disabled = del.disabled = true;
    let r;
    try { r = await postJSON('api/npc/name', body); }
    catch (e) { r = { ok: false, error: String((e && e.message) || e) }; }
    if (!r || !r.ok) {
      said.textContent = 'not changed: ' + ((r && r.error) || 'no answer');
      unlock();
      return;
    }
    host.textContent = r.deleted ? 'deleted' : (r.cleared ? 'name cleared' : 'renamed: ' + r.name);
    changed();
  };

  rename.onclick = () => {
    said.textContent = '';
    const input = document.createElement('input');
    input.type = 'text';
    input.maxLength = 64;
    input.value = row.name || '';
    const ok = btn('SAVE');
    const no = btn('CANCEL');
    ok.onclick = () => send({ npcId: row.npcId, name: input.value.trim() });
    no.onclick = () => { said.textContent = ''; };
    said.append(input, ok, no);
    input.focus();
  };
  clear.onclick = () => send({ npcId: row.npcId, clear: true });
  del.onclick = () => {
    said.textContent = '';
    const q = document.createElement('span');
    q.textContent = 'Delete their stored row? It cannot be undone. ';
    const yes = btn('DELETE');
    const no = btn('CANCEL');
    yes.onclick = () => send({ npcId: row.npcId, delete: true });
    no.onclick = () => { said.textContent = ''; };
    said.append(q, yes, no);
  };
  host.append(rename, clear, del, said);
}

// An actions column on the grid renderGrid drew into `host`, one cell per row. Returns false when the
// grid is not a persisted_npcs one (no npc_id column) or was redrawn while the owners were read.
export async function addPersonActions(host, cols, rows, changed) {
  const idAt = cols.indexOf('npc_id');
  const table = host.childNodes[0];
  if (idAt < 0 || !table) return false;
  const owners = await loadOwners();
  if (host.childNodes[0] !== table) return false;
  const nameAt = cols.indexOf('display_name');
  const carriedAt = cols.indexOf('carried');
  const [head, ...trs] = table.childNodes;
  const th = document.createElement('th');
  th.textContent = 'actions';
  head.append(th);
  rows.forEach((r, i) => {
    const tr = trs[i];
    if (!tr) return;
    const td = document.createElement('td');
    const cell = document.createElement('span');
    renderPersonActions(cell, {
      npcId:   String(r[idAt]),
      name:    nameAt >= 0 && r[nameAt] != null ? String(r[nameAt]) : '',
      carried: carriedAt >= 0 && Number(r[carriedAt]) === 1,
      owner:   owners.get(String(r[idAt])) || '',
    }, { changed });
    td.append(cell);
    tr.append(td);
  });
  return true;
}
