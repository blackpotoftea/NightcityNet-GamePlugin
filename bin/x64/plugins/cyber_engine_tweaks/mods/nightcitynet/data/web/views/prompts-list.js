// prompts-list.js — the template list as the folder on disk: each folder a row that opens, its files inside.
// Pure, so web/tests/test_prompts_list.mjs reads it headless. prompt-editor.md §4.8.
'use strict';

// files: /api/templates rows. q: the filter, lowercased. Returns the root node {path, folders, files}: folders
// first, by name, then files by name; with a filter only the files that match and the folders holding them.
export function treeOf(files, q) {
  const root = { path: '', folders: [], files: [] };
  const byPath = new Map([['', root]]);
  const folderOf = (path) => {
    if (byPath.has(path)) return byPath.get(path);
    const cut = path.lastIndexOf('/');
    const node = { path, folders: [], files: [] };
    folderOf(cut < 0 ? '' : path.slice(0, cut)).folders.push(node);
    byPath.set(path, node);
    return node;
  };
  for (const f of files) {
    if (q && !f.name.toLowerCase().includes(q)) continue;
    const cut = f.name.lastIndexOf('/');
    folderOf(cut < 0 ? '' : f.name.slice(0, cut)).files.push(f);
  }
  const sort = (n) => {
    n.folders.sort((a, b) => a.path.localeCompare(b.path));
    n.files.sort((a, b) => a.name.localeCompare(b.name));
    n.folders.forEach(sort);
  };
  sort(root);
  return root;
}

// How many files the tree holds.
export function shownCount(node) {
  return node.files.length + node.folders.reduce((n, f) => n + shownCount(f), 0);
}

// Every file name under a folder, for "is the open file in here" and the broken mark on a closed folder.
export function namesIn(node) {
  return [...node.files.map((f) => f.name), ...node.folders.flatMap(namesIn)];
}
