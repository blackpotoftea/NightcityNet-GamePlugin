// linediff.js — a line diff for the prompt preview: what an edit changed, line by line. LCS, so the
// answer is minimal; past kMaxCells the table would cost more than it shows, and the whole text is one
// replace instead -- said by `capped`, never passed off as a diff.
'use strict';

const kMaxCells = 4_000_000;

// a, b: strings. -> { ops: [{op: '=' | '-' | '+', text}], capped }
export function lineDiff(a, b) {
  const x = String(a ?? '').replace(/\r\n/g, '\n').split('\n');
  const y = String(b ?? '').replace(/\r\n/g, '\n').split('\n');
  // The common head and tail first: an edit is usually a few lines in a long file.
  let head = 0;
  while (head < x.length && head < y.length && x[head] === y[head]) head++;
  let tail = 0;
  while (tail < x.length - head && tail < y.length - head &&
         x[x.length - 1 - tail] === y[y.length - 1 - tail]) tail++;
  const xs = x.slice(head, x.length - tail), ys = y.slice(head, y.length - tail);
  const ops = x.slice(0, head).map((text) => ({ op: '=', text }));
  let capped = false;
  if ((xs.length + 1) * (ys.length + 1) > kMaxCells) {
    capped = true;
    for (const text of xs) ops.push({ op: '-', text });
    for (const text of ys) ops.push({ op: '+', text });
  } else {
    const w = ys.length + 1;
    const len = new Uint32Array((xs.length + 1) * w);
    for (let i = xs.length - 1; i >= 0; i--)
      for (let j = ys.length - 1; j >= 0; j--)
        len[i * w + j] = xs[i] === ys[j] ? len[(i + 1) * w + j + 1] + 1
                                         : Math.max(len[(i + 1) * w + j], len[i * w + j + 1]);
    let i = 0, j = 0;
    while (i < xs.length && j < ys.length) {
      if (xs[i] === ys[j]) { ops.push({ op: '=', text: xs[i] }); i++; j++; }
      else if (len[(i + 1) * w + j] >= len[i * w + j + 1]) ops.push({ op: '-', text: xs[i++] });
      else ops.push({ op: '+', text: ys[j++] });
    }
    while (i < xs.length) ops.push({ op: '-', text: xs[i++] });
    while (j < ys.length) ops.push({ op: '+', text: ys[j++] });
  }
  for (const text of x.slice(x.length - tail)) ops.push({ op: '=', text });
  return { ops, capped };
}

// How many lines each side changed: { added, removed }.
export function diffCounts(ops) {
  let added = 0, removed = 0;
  for (const o of ops) { if (o.op === '+') added++; else if (o.op === '-') removed++; }
  return { added, removed };
}
