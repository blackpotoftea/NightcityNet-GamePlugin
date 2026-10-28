// mode-inja.js — CodeMirror 5 syntax mode for the INJA dialect our templates are written in.
//
// Derived from CodeMirror 5's own jinja2 mode, MIT:
//   https://cdn.jsdelivr.net/npm/codemirror@5.65.16/mode/jinja2/jinja2.js
// © Marijn Haverbeke and others. Diff it against that URL to see the three divergences below.
//
// WHY A FORK AND NOT THE STOCK MODE. Inja is not Jinja2, and the stock mode is wrong for us in a way
// that shows up on the very first file you open:
//
//   1. NO LINE STATEMENTS. The jinja2 mode treats a leading `#` as a tag and `##` as a comment to
//      end of line. We disable line statements in the engine on purpose (InjaTemplater.cpp:591 sets
//      set_line_statement("\x01")) so that a Markdown "## Background" in system.tpl is TEXT. Left
//      stock, every heading in the file paints as a comment -- and system.tpl is 372 lines of
//      Markdown-shaped prose. That branch, and `lineComment`, are gone.
//   2. RAW BLOCKS SUPPRESS. `{% raw %}` is in the stock keyword list but does nothing: `{{ x }}`
//      inside a raw block still paints as an expression when it is literal text. Handled here.
//      (Raw is a MinLL/inja addition, harmless on upstream inja where it simply never appears.)
//   3. KEYWORDS ARE INJA'S. The stock list is 54 Django-era words -- ifchanged, blocktrans,
//      widthratio, ssi. Inja has about a dozen statements. A keyword only matches INSIDE a tag, so
//      the noise was never visible in prose; it was visible as `{% load %}` lighting up like a
//      statement we do not have. `elif` is MinLL's spelling; upstream inja writes `else if`, and
//      both highlight because `else` and `if` are separately keywords.
//
// Loaded as a plain <script> after codemirror.js — it defines a global mode, not a module.

(function(mod) {
  if (typeof exports == "object" && typeof module == "object")        // CommonJS
    mod(require("../../lib/codemirror"));
  else if (typeof define == "function" && define.amd)                 // AMD
    define(["../../lib/codemirror"], mod);
  else                                                                 // plain browser
    mod(CodeMirror);
})(function(CodeMirror) {
  "use strict";

  CodeMirror.defineMode("inja", function() {
    // Inja's actual statement vocabulary. `elif` is MinLL/inja; the rest are upstream.
    var keywords = ["and", "or", "not", "in", "is",
                    "if", "else", "elif", "endif",
                    "for", "endfor",
                    "include", "set",
                    "block", "endblock", "extends",
                    "raw", "endraw"],
        operator = /^[+\-*&%=<>!?|~^]/,
        sign     = /^[:\[\(\{]/,
        atom     = ["true", "false", "null"],
        number   = /^(\d[+\-\*\/])?\d+(\.\d+)?/,
        // Whitespace-control variants ({%- raw -%}) count, and so does any spacing inside.
        RAW_OPEN  = /^\{%[-\s]*raw[-\s]*%\}/,
        RAW_CLOSE = /^\{%[-\s]*endraw[-\s]*%\}/;

    keywords = new RegExp("((" + keywords.join(")|(") + "))\\b");
    atom     = new RegExp("((" + atom.join(")|(") + "))\\b");

    function tokenBase(stream, state) {
      var ch = stream.peek();

      // Divergence 2: inside a raw block nothing is markup until endraw. Consume a character
      // before skipping so the token can never be zero-length -- CM aborts the mode if it is.
      if (state.inraw) {
        if (stream.match(RAW_CLOSE)) { state.inraw = false; return "tag"; }
        stream.next();
        if (!stream.skipTo("{%")) stream.skipToEnd();
        return null;
      }

      if (state.incomment) {
        if (!stream.skipTo("#}")) {
          stream.skipToEnd();
        } else {
          stream.eatWhile(/\#|}/);
          state.incomment = false;
        }
        return "comment";

      } else if (state.intag) {
        if (state.operator) {
          state.operator = false;
          if (stream.match(atom)) return "atom";
          if (stream.match(number)) return "number";
        }
        if (state.sign) {
          state.sign = false;
          if (stream.match(atom)) return "atom";
          if (stream.match(number)) return "number";
        }

        if (state.instring) {
          if (ch == state.instring) state.instring = false;
          stream.next();
          return "string";
        } else if (ch == "'" || ch == '"') {
          state.instring = ch;
          stream.next();
          return "string";
        } else if (state.inbraces > 0 && ch == ")") {
          stream.next();
          state.inbraces--;
        } else if (ch == "(") {
          stream.next();
          state.inbraces++;
        } else if (state.inbrackets > 0 && ch == "]") {
          stream.next();
          state.inbrackets--;
        } else if (ch == "[") {
          stream.next();
          state.inbrackets++;
        } else if (stream.match(state.intag + "}") ||
                   (stream.eat("-") && stream.match(state.intag + "}"))) {
          state.intag = false;
          return "tag";
        } else if (stream.match(operator)) {
          state.operator = true;
          return "operator";
        } else if (stream.match(sign)) {
          state.sign = true;
        } else {
          if (stream.eat(" ") || stream.sol()) {
            if (stream.match(keywords)) return "keyword";
            if (stream.match(atom)) return "atom";
            if (stream.match(number)) return "number";
            if (stream.sol()) stream.next();
          } else {
            stream.next();
          }
        }
        return "variable";

      } else if (stream.match(RAW_OPEN)) {
        state.inraw = true;
        return "tag";

      } else if (stream.eat("{")) {
        if (stream.eat("#")) {
          state.incomment = true;
          if (!stream.skipTo("#}")) {
            stream.skipToEnd();
          } else {
            stream.eatWhile(/\#|}/);
            state.incomment = false;
          }
          return "comment";

        } else if ((ch = stream.eat(/\{|%/))) {
          state.intag = ch;
          state.inbraces = 0;
          state.inbrackets = 0;
          if (ch == "{") state.intag = "}";
          stream.eat("-");
          return "tag";
        }
      }
      // Divergence 1: no `#` line-statement branch. A leading # is prose.
      stream.next();
    }

    return {
      startState: function() {
        return {
          tokenize: tokenBase,
          inbrackets: 0,
          inbraces: 0,
          incomment: false,
          instring: false,
          intag: false,
          inraw: false
        };
      },
      token: function(stream, state) {
        return state.tokenize(stream, state);
      },
      blockCommentStart: "{#",
      blockCommentEnd: "#}"
      // Divergence 1 again: no `lineComment`. `##` is a Markdown heading here, not a comment,
      // and CM's comment command must never offer to insert one.
    };
  });

  CodeMirror.defineMIME("text/x-inja", "inja");
});
