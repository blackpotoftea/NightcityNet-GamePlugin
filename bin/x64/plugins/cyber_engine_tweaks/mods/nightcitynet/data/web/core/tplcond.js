// tplcond.js — the {% if %} that decides whether a template says anything, read off its source so the prompt
// preview can name it: a file wrapped whole in one condition, and the branch an include sits in.
// A reading for the reader, never a second evaluator: the engine decides, this only quotes the condition.
'use strict';

const kTag = /\{%-?\s*(if|else\s+if|else|endif)\b([\s\S]*?)-?%\}/g;

function stripComments(src) {
  return String(src ?? '').replace(/\{#[\s\S]*?#\}/g, '');
}

// The condition C when the file is `{% if C %} … {% endif %}` and nothing else; null otherwise.
export function leadingCondition(source) {
  const src = stripComments(source).trim();
  const first = /^\{%-?\s*if\b([\s\S]*?)-?%\}/.exec(src);
  if (!first) return null;
  let depth = 0;
  kTag.lastIndex = 0;
  for (let m; (m = kTag.exec(src));) {
    if (m[1] === 'if') depth++;
    else if (m[1] === 'endif' && --depth === 0) {
      const rest = src.slice(m.index + m[0].length).replace(/\{\{\s*""\s*\}\}/g, '').trim();
      return rest ? null : first[1].trim();
    } else if (depth === 1 && m[1] !== 'endif') return null;   // an else at the top: not one condition
  }
  return null;
}

// The whole condition under which `{% include "key" %}` in `source` runs: every enclosing branch, an else as
// `not (…)`, an else-if with the branches before it ruled out. null when it is in no if, or not there at all.
export function guardOf(source, key) {
  const src = stripComments(source);
  const at = src.search(new RegExp('\\{%-?\\s*include\\s+"' + key.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '"'));
  if (at < 0) return null;
  const stack = [];
  kTag.lastIndex = 0;
  for (let m; (m = kTag.exec(src)) && m.index < at;) {
    const cond = m[2].trim();
    if (m[1] === 'if') stack.push({ conds: [cond], now: cond });
    else if (m[1] === 'endif') stack.pop();
    else if (stack.length) {
      const top = stack[stack.length - 1];
      const ruledOut = 'not (' + top.conds.join(' or ') + ')';
      top.now = m[1] === 'else' ? ruledOut : ruledOut + ' and ' + cond;
      if (m[1] !== 'else') top.conds.push(cond);
    }
  }
  if (!stack.length) return null;
  return stack.length === 1 ? stack[0].now : stack.map((s) => '(' + s.now + ')').join(' and ');
}

// The variable a failed render names: "<string>:10 variable 'ctx.engagement.termText' not found".
export function missingVariable(why) {
  const m = /variable '([^']+)' not found/.exec(String(why ?? ''));
  return m ? m[1] : null;
}
