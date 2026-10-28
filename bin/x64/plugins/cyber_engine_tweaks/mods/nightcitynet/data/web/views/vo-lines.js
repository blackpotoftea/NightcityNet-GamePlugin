// vo-lines.js — the game's own lines for one voice: hear them, mark them, clone or re-clone from the
// mark. ONE implementation for the NPC tab's VOICE pane and the Voices tab's V rows, which have no
// NPC sheet to hang a pane on.
'use strict';

import { getJSON, postJSON } from '../core/api.js';
import { h3, kv } from '../core/dom.js';
import { canCloneVoices, voClonePermitted, voiceSampleWindow } from '../core/store.js';

// One player for the whole pane, so starting a second clip stops the first rather than layering it.
// AWAITS THE PLAY. `play()` returns a promise that REJECTS -- most often NotAllowedError, because the
// browser wants a user gesture and the fetch before this consumed it. Swallowing that is exactly why
// a click could do nothing at all with no error anywhere: the sound never started and nothing said so.
let player = null;
// Stops whatever is playing. Called when the pane is re-rendered or the tab is switched away: audio
// used to keep playing with no control left on screen, and each clip's multi-MB data URL stayed
// reachable through the paused element until the next one replaced it.
export function stopVoicePlayback() {
  if (!player) return;
  player.pause();
  player.src = '';
  player = null;
}
export async function play(mime, b64) {
  stopVoicePlayback();
  player = new Audio('data:' + mime + ';base64,' + b64);
  await player.play();
}

// FETCHING THE DECODER, ONCE PER SESSION. Without vgmstream nothing in this pane can ever play, and
// the only way to get it on a deployed install is this route -- so the pane asks for it rather than
// making the user find out by pressing play and reading a refusal.
//
// ONE ATTEMPT. It is a 4.4 MB download; retrying it on every pane open would hammer the network for
// somebody who is offline, and a machine with no connection would spend the wait on every character
// they click. A failure is remembered and offered as a button instead.
//
//   null = untried | Promise = in flight | 'ok' | any other string = the reason it failed
let decoderState = null;

function decoderReady() { return decoderState === 'ok'; }
function decoderFailure() {
  return (typeof decoderState === 'string' && decoderState !== 'ok') ? decoderState : '';
}

// WHERE TO PUT IT BY HAND, kept from the last answer. The server sends this on success AND failure,
// and a failure that does not end in "put this file here" leaves the feature dead for anyone the
// automatic path does not work for -- a proxy, an antivirus, a Windows build without tar.exe.
let decoderHow = null;   // { manualPath, downloadUrl, setting }

// ONE sentence per failure, decided here rather than at each render site. Two call sites with their
// own fallback strings meant the same failure read differently depending which pane you stood on.
// String() because a non-conforming body could otherwise put an object in here, which renders as
// "[object Object]" and then poisons the state check below.
function decoderReason(r, thrown) {
  if (thrown) {
    const msg = String((thrown && thrown.message) || thrown);
    // The same translation button() does, applied here because the auto-fetch does not go through it.
    return /Failed to fetch|NetworkError|Load failed/i.test(msg)
             ? 'the panel could not reach the mod — is the game (or the harness) running?'
             : msg;
  }
  const e = r && r.error;
  return e ? String(e) : 'the decoder could not be fetched';
}

// A HUNG DOWNLOAD MUST STILL FAIL. postJSON has no timeout, so a stalled transfer left decoderState
// as a pending promise forever: the box read "Fetching…" permanently, no retry was ever offered
// (retry only renders from a failure STRING), and any ▶ pressed in the meantime stayed disabled and
// spinning. A stalled 4.4 MB transfer is exactly the case this feature exists for.
const kDecoderTimeoutMs = 180000;

function fetchDecoder() {
  if (decoderState === 'ok') return Promise.resolve({ ok: true });
  // A previous failure is NOT retried automatically -- only by an explicit press.
  if (decoderState && typeof decoderState.then !== 'function') {
    return Promise.resolve({ ok: false, error: decoderFailure() });
  }
  if (!decoderState) {
    const req = postJSON('api/vo/decoder', {}).then((r) => {
      if (r && r.manualPath) {
        decoderHow = { manualPath: r.manualPath, downloadUrl: r.downloadUrl, setting: r.setting };
      }
      // `ok` is the sentinel for "installed". A server error string of exactly "ok" would otherwise
      // land in the slot and report the decoder as ready.
      decoderState = (r && r.ok) ? 'ok' : decoderReason(r);
      if (decoderState === 'ok' && !(r && r.ok)) decoderState = 'the decoder could not be fetched';
      return r && r.ok ? r : { ok: false, error: decoderState };
    }).catch((e) => {
      decoderState = decoderReason(null, e);
      return { ok: false, error: decoderState };
    });

    let timer = null;
    const timeout = new Promise((resolve) => {
      timer = setTimeout(() => {
        decoderState = 'the download did not finish within three minutes';
        resolve({ ok: false, error: decoderState });
      }, kDecoderTimeoutMs);
    });
    decoderState = Promise.race([req, timeout]).then((r) => { clearTimeout(timer); return r; });
  }
  return decoderState;
}

// Renders "or do it yourself" under a failure. Selectable text, because the whole point is that
// somebody is going to copy the path into a file explorer and the URL into a browser.
function manualHelp(host) {
  if (!decoderHow || !decoderHow.manualPath) return;
  const wrap = document.createElement('div');
  wrap.className = 'vo-manual';

  const line = (label, value) => {
    const row = document.createElement('div');
    const b = document.createElement('b');
    b.textContent = label + ' ';
    const v = document.createElement('code');
    v.textContent = value;          // textContent: a path from the server, never markup
    row.append(b, v);
    wrap.append(row);
  };

  const intro = document.createElement('div');
  intro.className = 'txt dim';
  intro.textContent = 'You can also install it by hand: download the archive, and put ' +
                      'vgmstream-cli.exe at the path below. It is picked up on the next open — ' +
                      'no restart, nothing else to set.';
  wrap.append(intro);
  line('download', decoderHow.downloadUrl || 'https://vgmstream.org');
  line('put it at', decoderHow.manualPath);
  if (decoderHow.setting) {
    const note = document.createElement('div');
    note.className = 'txt dim';
    note.textContent = 'Anywhere else works too — set ' + decoderHow.setting +
                       ' to that absolute path instead.';
    wrap.append(note);
  }
  host.append(wrap);
}

// Clears a remembered failure so a press can try again.
function retryDecoder() { decoderState = null; return fetchDecoder(); }

// TEST SEAM, and the reason it exists: decoderState is a module singleton by design (one download
// per session across every pane), which makes it the one thing a test cannot set up independently.
// Without this, each scenario inherits the previous one's decoder -- and the two cases that matter
// most, a SUCCESSFUL fetch and a press racing an in-flight one, are exactly the ones that need a
// clean slate. Not called by any view.
export function resetDecoderStateForTests() { decoderState = null; decoderHow = null; }

// Where a click reports itself. A button that silently returns is the failure this pane shipped with:
// an unreachable server, a refused decode and a blocked autoplay all looked like a working click.
//
// GENERATION-STAMPED. say() resolves sayFn at CALL time, so a button left over from a previous pane
// -- a clip decode is ~225 ms cold, easily long enough to click another character -- would write its
// result into the NEW pane's status line, reporting one person's clip under another's name.
let sayFn = null;
let sayGen = 0;
function say(msg, bad, gen) {
  if (gen !== undefined && gen !== sayGen) return;
  if (sayFn) sayFn(msg, bad);
}

// .vbtn is the Voices tab's button and every stylesheet is global, so this reuses it rather than
// growing a second button class that would drift from it.
// `report` is where the outcome is said: the pane's top note, unless the caller has a nearer one.
export function button(host, label, cls, fn, report) {
  const b = document.createElement('button');
  b.className = 'vbtn ' + (cls || '');
  b.textContent = label;
  const help = () => b.getAttribute && b.getAttribute('data-help');
  const tell = report || say;
  b.onclick = async () => {
    if (b.disabled) return;
    // The generation this click BELONGS to. Its result may only be reported if that pane is still up.
    const gen = sayGen;
    b.disabled = true;
    // SPIN A GLYPH, NOT THE BUTTON. Rotating the element rotated its border, background and padding,
    // and swapping the label to one character collapsed "▶ hear this voice" from ~140px to ~28px and
    // reflowed the row on every click. The label stays; the class does the work.
    b.classList.add('busy');
    tell('', false, gen);
    try {
      await fn();
    } catch (e) {
      const msg = String((e && e.message) || e);
      b.title = msg;
      // NAME THE CASES. They need different fixes and are indistinguishable from the click itself.
      // `Failed to fetch` is what a dead DLL produces; a status-only failure now arrives carrying the
      // server's own sentence, so it is reported verbatim rather than guessed at.
      tell(/NotAllowedError|gesture|interact|play\(\)/i.test(msg)
            ? 'the browser blocked playback — click the page once, then press ▶ again'
            : /Failed to fetch|NetworkError|Load failed/i.test(msg)
              ? 'the panel could not reach the mod — is the game (or the harness) running?'
              : msg,
          true, gen);
    }
    b.classList.remove('busy');
    b.disabled = false;
    // Restore the explanatory tooltip a failure overwrote, rather than leaving the last error on a
    // button that now works.
    if (help()) b.title = help();
  };
  host.append(b);
  return b;
}

// Which render is current. A pane can take a while -- several /api/voice probes, and a first
// /api/vo/lines that waits for the archive index to mount -- and opening another voice in the
// meantime must not have the older answer land on top of the newer one.
let voGen = 0;

// Leaving a pane: its audio stops and any render still in flight may no longer paint.
export function leaveVoicePane() { stopVoicePlayback(); ++voGen; }

// A new render owns the pane from here: `note` is where its buttons report. Returns its generation.
export function beginVoicePane(note) {
  const gen = ++voGen;
  sayGen = gen;              // buttons made below may only report while this pane is the current one
  stopVoicePlayback();       // a clip from the previous voice must not outlive its pane
  sayFn = (msg, bad) => {
    note.textContent = msg || '';
    note.className = 'vo-note' + (bad ? ' bad' : '');
  };
  return gen;
}

export function isCurrentVoicePane(gen) { return gen === voGen; }

// The last clone's outcome, {npcId, text}. State, not a DOM write: a clone ends by repainting the pane
// to show the new voice, and that repaint would wipe a line written straight into it. ONE-SHOT: the
// next render of that voice shows it and drops it, so a later visit cannot show a stale claim.
let lastClone = null;

// A double-click is ONE decision: its second click lands before anybody has read "sure?".
const kArmSettleMs = 400;

// The "from the game" section. `idKey` is what a mark and a clone are filed under; `candidates` are
// the speaker spellings to try; `row`/`key` are the voice row the pane found, if any; `repaint`
// re-renders the whole pane after a clone, with `scroller` kept where the reader was.
export async function renderGameLines(host, { gen, idKey, candidates, row, key, repaint, scroller }) {
  const stale = () => gen !== voGen;
  const gameWrap = document.createElement('div');
  gameWrap.append(h3('from the game'));
  host.append(gameWrap);

  // The slow one, and the only place a first-of-session wait is measured in seconds.
  const waiting = document.createElement('div');
  waiting.className = 'vo-loading';
  waiting.textContent = 'reading the game’s VO index — the first character of a session takes a moment';
  gameWrap.append(waiting);

  let vo = null;
  // The tag the lines came back under is what a mark is filed against -- not the npcId, and not
  // whichever spelling happened to be tried first.
  let speakerKey = (candidates[0] || idKey).toLowerCase();
  // KEEP THE LAST REASON. Every spelling that misses throws, and discarding all of them left one flat
  // "needs RedFS built in" covering a missing build, a wrong voiceTag and a mounting depot alike --
  // so on a pane that is GUESSING AT SPELLINGS, the server's own "no lines for speaker 'palmer'" was
  // the one message never shown.
  let voWhy = '';
  // A VO filename is `panam_q202_f_<hash>.wem`, so the speaker token is a short name -- never
  // `Character.Panam`. Try the same candidates in order and take the first that answers; whichever
  // key the voice was filed under is overwhelmingly the one the VO uses too.
  for (const c of candidates) {
    try {
      // npcId goes with the request: the mark on the response is THIS character's, and a generic
      // voiceTag can belong to several, so the tag alone cannot answer it.
      const r = await getJSON('api/vo/lines?speaker=' + encodeURIComponent(c.toLowerCase()) +
                              '&clean=1&npcId=' + encodeURIComponent(idKey));
      // THE SERVER'S OWN ANSWER, not the spelling we tried: cast.json resolves "viktor" to `victor`,
      // and filing a mark under what we ASKED puts it where nothing will look for it.
      if (r && r.ok) { vo = r; speakerKey = (r.speaker || c).toLowerCase(); break; }
    } catch (e) {
      voWhy = String((e && e.message) || e);
      // ONLY A 404 MEANS "TRY THE NEXT SPELLING". A 501 (no RedFS), 503 (the depot did not mount) or
      // 500 says the catalog itself is unavailable, and grinding through three more spellings would
      // turn that into "this character has no VO" -- which is a different problem with a different
      // fix, and the one the collapsed status codes used to hide.
      if (e && e.status && e.status !== 404) break;
    }
  }

  if (stale()) return;
  waiting.remove();

  if (!vo || !vo.ok) {
    const t = document.createElement('div');
    t.className = 'txt dim';
    // Three different reasons land here and they need different fixes, so show what came back rather
    // than one flat "unavailable".
    // The server's sentence, verbatim, whichever of the three it was.
    t.textContent = voWhy || 'The game-VO catalog did not answer.';
    gameWrap.append(t);
    return;
  }

  // WHAT IS MARKED WINS over what the recipe proposes. Once somebody has chosen, reverting to a
  // suggestion every time the tab opens would quietly discard their decision.
  const marked = new Set(Array.isArray(vo.marked) ? vo.marked : []);
  const isMarked = marked.size > 0;

  // THE SERVER RANKED THESE. This used to be `isMarked ? marked : authored.size ? ... : pick`,
  // which put the precedence rule in two places at once. `selectedFrom` says which won.
  const authored = new Set(Array.isArray(vo.shipped) ? vo.shipped : []);
  const chosen = new Set(Array.isArray(vo.selection) ? vo.selection : []);
  const from = vo.selectedFrom || 'none';

  // Offer the suggestion alongside the lines, so a marked selection can still be revisited: without
  // both, changing your mind means finding three clips again by hand.
  const byHash = new Map();
  for (const l of vo.lines) byHash.set(l.hash, l);
  for (const l of vo.pick) if (!byHash.has(l.hash)) byHash.set(l.hash, l);
  // DEDUPED BY HASH. A hash repeated within `pick` would otherwise get two rows sharing one entry in
  // `chosen`, so ticking one box silently changed the other's meaning.
  const offer = [];
  const offered = new Set();
  const addOffer = (l) => { if (l && !offered.has(l.hash)) { offered.add(l.hash); offer.push(l); } };
  for (const h of chosen) addOffer(byHash.get(h));
  for (const l of vo.pick) if (!chosen.has(l.hash)) addOffer(l);

  // A MISSING PREREQUISITE IS A STANDING FACT, not a per-click surprise. Without a decoder nothing
  // here will ever play, and finding that out by pressing ▶ and reading a bare 404 is exactly how
  // this went wrong once. The listing reports the capability, so this costs no decode and no probe.
  if (vo.decoder === false && !decoderReady()) {
    const box = document.createElement('div');
    gameWrap.append(box);

    // ONE RENDERER FOR ALL THREE STATES, re-run whenever the state moves. Two hand-written branches
    // drifted the moment they existed: they disagreed about what a retry reports, they used two
    // different fallback sentences for the same failure, and NEITHER undid the failure UI on success
    // -- so a working decoder was announced underneath a still-live "try again" and a hand-install
    // path telling you to go get it.
    const paint = (state, reason) => {
      box.textContent = '';
      box.className = state === 'failed' ? 'note' : '';
      const t = document.createElement('div');
      t.className = state === 'failed' ? 'txt' : 'txt dim';
      box.append(t);

      if (state === 'fetching') {
        t.textContent = 'Fetching the audio decoder (~4.4 MB, once) so these lines can be played…';
        return;
      }
      if (state === 'ok') {
        t.textContent = 'Decoder installed. Press ▶ on any line.';
        return;
      }
      t.textContent = 'The audio decoder could not be fetched: ' + reason +
                      '  Browsing and marking still work.';
      manualHelp(box);
      button(box, 'try again', '', async () => {
        paint('fetching');
        const again = await retryDecoder();
        if (!again || !again.ok) {
          paint('failed', decoderReason(again));
          throw new Error(decoderReason(again));
        }
        paint('ok');
        say('decoder installed — press ▶ to hear a line', false, gen);
      });
    };

    const failed = decoderFailure();
    if (failed) {
      // Remembered from an earlier attempt: say what went wrong and offer a press, rather than
      // silently re-downloading 4.4 MB every time a character is opened.
      paint('failed', failed);
    } else {
      paint('fetching');
      fetchDecoder().then((r) => {
        if (stale()) return;
        paint(r && r.ok ? 'ok' : 'failed', decoderReason(r));
      });
    }
  }

  const count = document.createElement('div');
  count.className = 'meta';
  kv(count, 'lines', vo.lines.length);
  const countCell = kv(count, 'suggested', chosen.size);
  const budget = kv(count, 'approx', '—');
  gameWrap.append(count);

  // A checkbox per offered hash, so a save can put the boxes back to what the server actually kept.
  const boxes = new Map();
  let onToggle = () => {};

  // MARKED BUT NOT LISTED. `marked` comes back by npcId with no speaker filter, while the rows are
  // one speaker's lines filtered by clean=1 -- so a previously marked line can have no row here. It
  // used to stay in `chosen` invisibly and get re-sent, and since the server rejects the whole update
  // if one hash misses, the pane could not make its own mark saveable again. Say so, and drop them
  // from the selection rather than carrying a hash the user cannot see or untick.
  const orphaned = [...chosen].filter((h) => !byHash.has(h));
  if (orphaned.length) {
    for (const h of orphaned) chosen.delete(h);
    const t = document.createElement('div');
    t.className = 'txt dim';
    t.textContent = orphaned.length + ' marked line(s) are not in this list — a processed-context ' +
                    'line, or another language. They are left saved but cannot be edited here; ' +
                    'saving now would drop them.';
    gameWrap.append(t);
  }

  // Exact where the server measured it, estimated from bytes where it did not -- and the label says
  // which, since "approx 14.9 s" and "14.9 s" mean different things against a cap. The old estimate
  // alone could be out by the 2.6x VBR spread it was warning about.
  //
  // BOTH ENDS, AND THE SERVICE'S OWN: the cap was 15 hard-coded, which is Inworld's. A floor matters
  // more -- ElevenLabs refuses a sample under 4.6 s and game lines run 1-3 s, so "3.7 s" rendered as
  // an ordinary number for a clone that could only fail.
  const refreshBudget = () => {
    const win = voiceSampleWindow();
    let secs = 0, bytes = 0, estimated = 0;
    for (const h of chosen) {
      const l = byHash.get(h);
      if (!l) continue;
      if (l.seconds > 0) { secs += l.seconds; } else { bytes += l.bytes || 0; ++estimated; }
    }
    secs += bytes * 9.4 / 96000;
    const over  = secs > win.max;
    const under = win.min > 0 && secs < win.min;
    budget.textContent = '';
    const b = document.createElement('b');
    b.textContent = estimated ? 'approx ' : '';
    let tail = '';
    if (over)  tail = '  OVER ' + win.max + ' s';
    // Not a refusal: the clone tops up from their other lines to reach it. Says so, because a bare
    // warning next to a clone that then succeeds is worse than no warning.
    else if (under) tail = '  under ' + win.min + ' s — more lines will be added to reach it';
    budget.append(b, document.createTextNode(secs.toFixed(1) + ' s' + tail));
    budget.className = 'vo-budget' + (over ? ' over' : (under ? ' warn' : ''));
  };
  refreshBudget();

  // THE PICK, not the longest lines. Sorting by length puts the ending montage on top for most
  // characters, which is processed audio over a score and the worst possible clone reference.
  const list = document.createElement('div');
  list.className = 'vo-lines';
  const addRow = (l) => {
    const r = document.createElement('div');
    r.className = 'vo-line';
    const tick = document.createElement('input');
    tick.type = 'checkbox';
    tick.checked = chosen.has(l.hash);
    tick.title = 'mark this line as part of the clone reference';
    boxes.set(l.hash, tick);
    tick.onchange = () => {
      if (tick.checked) chosen.add(l.hash); else chosen.delete(l.hash);
      onToggle();
    };
    const nm = document.createElement('span');
    nm.className = 'nm';
    nm.textContent = l.file;
    nm.title = l.path;
    const sc = document.createElement('span');
    sc.className = 'sc';
    sc.textContent = l.scene;
    // Coloured, not just labelled: the point is seeing at a glance which lines are the shipped
    // default, while the recipe's suggestions sit beside them unticked.
    if (authored.has(l.hash)) {
      r.classList.add('authored');
      sc.textContent += '  · shipped';
      sc.title = 'the shipped default clones this character from this line';
    }
    const by = document.createElement('span');
    by.className = 'by';
    // Length, not size -- a 61%-bigger line can be 27% shorter. KB only when there is no duration.
    by.textContent = l.seconds > 0 ? l.seconds.toFixed(1) + ' s'
                                   : Math.round(l.bytes / 1024) + ' KB';
    r.append(tick, nm, sc, by);
    button(r, '▶', '', async () => {
      // If the auto-fetch is still in flight, WAIT for it rather than reporting "no decoder" -- the
      // press and the download race on the first pane of a session, and the press usually wins.
      if (vo.decoder === false && !decoderReady() && !decoderFailure()) {
        say('fetching the decoder first…', false, gen);
        // REPORT THE FETCH'S OWN FAILURE. Throwing this away meant the handler carried on to the clip
        // route and reported ITS refusal -- so after waiting out a failed 4.4 MB download you were
        // told to set voices.vgmstream_exe, while the box above simultaneously said "no internet
        // connection". Two explanations of one event, and the wrong one in the place you were looking.
        const got = await fetchDecoder();
        if (!got || !got.ok) throw new Error(decoderReason(got));
      }
      const c = await getJSON('api/vo/clip?hash=' + encodeURIComponent(l.hash));
      // THROW, do not shrug. `{ok:false}` used to fall out of this handler as a no-op, so a decoder
      // that refused and a clip that played looked the same from the outside.
      if (!c || !c.ok) throw new Error((c && c.error) || 'the clip could not be decoded');
      await play(c.mime, c.audioB64);
      say('playing ' + l.file + (c.seconds ? '  ' + c.seconds.toFixed(2) + ' s' : '') +
          (c.cached ? '  (cached)' : ''));
    });
    list.append(r);
  };
  for (const l of offer) addRow(l);
  gameWrap.append(list);

  // `vo.alts`, NOT `vo.lines`: the same mid-length band continued. Reaching into the full list would
  // offer the ending montage first -- what the band exists to remove.
  const spare = (Array.isArray(vo.alts) ? vo.alts : []).filter((l) => !offered.has(l.hash));
  if (spare.length) {
    const moreBar = document.createElement('div');
    moreBar.className = 'chips';
    const note = document.createElement('span');
    note.className = 'txt dim';
    const remaining = () => spare.length + ' more available';
    note.textContent = remaining();
    const moreBtn = button(moreBar, 'show 3 more', '', () => {
      // Unticked on arrival: `chosen` drives the budget, so appearing must not push a selection over
      // the 15 s trim while somebody is only browsing.
      for (const l of spare.splice(0, 3)) { addOffer(l); byHash.set(l.hash, l); addRow(l); }
      note.textContent = spare.length ? remaining() : 'that is every alternate the picker had';
      if (!spare.length) moreBtn.remove();
      refreshState();
    });
    moreBar.append(note);
    gameWrap.append(moreBar);
  }

  // MARKING IS NOT CLONING, and the button says so rather than leaving it to be discovered. A mark
  // writes data/vo_picks.json and spends nothing; the clone and re-clone beside it are what spend a
  // slot on the account shared with the Skyrim project.
  const bar = document.createElement('div');
  bar.className = 'chips';
  // THIS BAR ANSWERS BESIDE ITS BUTTONS. It sits under a screenful of clips, so the pane's top note is
  // out of view from here -- which is how a mark that saved looked like a click that did nothing.
  const barNote = document.createElement('span');
  barNote.className = 'vo-note';
  const tellBar = (msg, bad) => {
    barNote.textContent = msg || '';
    barNote.className = 'vo-note' + (bad ? ' bad' : '');
  };

  // THE SAVED TRUTH, tracked separately from the ticked boxes. Without this, a POST that failed left
  // every box ticked and the count reading "marked 3" -- the user reasonably believing it saved.
  let saved = new Set(marked);
  const dirty = () => chosen.size !== saved.size || [...chosen].some((h) => !saved.has(h));
  const refreshState = () => {
    const n = chosen.size;
    countCell.textContent = '';
    const b = document.createElement('b');
    // Three words for three claims -- collapsing them makes a guess look as settled as a choice.
    // The word comes from the server's own answer, so it cannot disagree with what is ticked.
    b.textContent = saved.size ? 'marked '
                               : from === 'shipped' ? 'shipped default '
                                                    : 'suggested ';
    countCell.append(b, document.createTextNode(String(n) + (dirty() ? '  UNSAVED' : '')));
    countCell.className = dirty() ? 'over' : '';
    markBtn.textContent = saved.size ? 'update mark' : 'mark for cloning';
    refreshBudget();
  };
  onToggle = refreshState;

  // ONE WRITE OF THE MARK, for all three buttons. RECONCILED WITH WHAT THE SERVER KEPT, never with
  // what was ticked: it resolves every hash against the catalog and can keep fewer than were sent.
  const saveMark = async (hashes) => {
    const r = await postJSON('api/vo/pick', { npcId: idKey, voiceTag: speakerKey, hashes });
    if (!r || !r.ok) throw new Error((r && r.error) || 'the mark was not saved');
    saved = new Set((r.lines || []).map((l) => l.hash));
    chosen.clear();
    for (const h of saved) chosen.add(h);
    for (const [h, box] of boxes) box.checked = chosen.has(h);
    refreshState();
  };

  const markBtn = button(bar, isMarked ? 'update mark' : 'mark for cloning', 'go', async () => {
    await saveMark([...chosen]);
    tellBar(saved.size ? 'marked ' + saved.size + ' clip(s) — nothing cloned yet' : 'mark cleared');
  }, tellBar);
  button(bar, 'clear', '', async () => {
    await saveMark([]);
    tellBar('mark cleared');
  }, tellBar);

  // CLONE FROM THE MARK. The server clones through the provisioner a turn uses and reads the mark
  // exactly as a turn would, so the ticks are saved as the mark first. `body.replace` re-makes a voice
  // already there; the server retires the old one only if it is provably ours and nobody else's.
  const clone = async (body, verb) => {
    if (!chosen.size) throw new Error('tick at least one line to clone from');
    const gen = sayGen;
    if (dirty() || !saved.size) await saveMark([...chosen]);
    const lines = saved.size;
    const t0 = Date.now();
    const tick = () => tellBar(verb + ' from ' + lines + ' line(s)… ' +
                               Math.round((Date.now() - t0) / 1000) + ' s');
    tick();
    const timer = setInterval(tick, 1000);
    let r;
    try {
      r = await postJSON('api/vo/clone', body);
    } finally {
      clearInterval(timer);
    }
    if (!r || !r.ok) throw new Error((r && r.error) || 'the clone was refused');
    const secs = ((r.ms || Date.now() - t0) / 1000).toFixed(1);
    if (r.state !== 'cloned') {
      tellBar('still ' + verb + ' after ' + secs + ' s — it lands when ' +
              (voiceSampleWindow().service || 'the voice service') +
              ' finishes, and the event feed says so');
      return;
    }
    const old = r.replaced;
    lastClone = { npcId: idKey, text: (old ? 're-cloned' : 'cloned') + ' in ' + secs + ' s from ' +
                  ((r.sources || []).length || lines) + ' line(s) → ' + r.voiceId +
                  (!old ? '' : old.deleted ? ' · the old voice was deleted'
                                           : ' · the old voice stays on the account: ' + (old.kept || '?')) };
    if (gen !== sayGen) return;   // another voice is open; the outcome waits for this one
    // Repainted so the top of the pane shows the new voice; kept where the reader was scrolled to.
    const at = scroller ? scroller.scrollTop : null;
    await repaint();
    if (scroller && typeof at === 'number') scroller.scrollTop = at;
  };

  // NOTHING TO CLONE WITH on a backend without the capability: the mark above still saves, because
  // choosing the lines is worth doing before a build that can clone reads them (§7).
  if (!canCloneVoices()) {
    tellBar('the TTS backend in use cannot clone voices — the mark is saved, nothing is cloned');
  } else if (!voClonePermitted()) {
    tellBar('no permission to use the game\'s voice lines (Voices tab) — the mark is saved, nothing is cloned');
  } else if (!(row && row.ok && row.voiceId)) {
    // WHAT IT COSTS depends on who clones: a shared account spends a real slot, a local server writes
    // a reference file. Naming the account on a local build sends somebody to check a bill they have not got.
    button(bar, 'clone from these', 'go', () => clone({ npcId: idKey }, 'cloning'), tellBar).title =
      (voiceSampleWindow().service === 'http'
        ? 'gives them a reference recording on the speech server — no account and no slot. '
        : 'spends one clone slot on the account shared with the Skyrim project, 6–11 s. ') +
      'Saves the ticks as the mark, then clones from it as the game would.';
  } else {
    // RE-CLONE ARMS FIRST, like the Voices tab's destructive buttons: it replaces the voice they speak
    // with, and the old one may be deleted. `row.key` is the row the pane found it under.
    const label = 're-clone from these';
    let armedUntil = 0;
    let armedAt = 0;
    const disarm = () => { armedUntil = 0; reclone.textContent = label; reclone.classList.remove('armed'); };
    const reclone = button(bar, label, 'warn', async () => {
      if (Date.now() - armedAt < kArmSettleMs) return;
      if (Date.now() >= armedUntil) {
        armedAt = Date.now();
        const mine = armedUntil = armedAt + 4000;
        reclone.textContent = 'sure?';
        reclone.classList.add('armed');
        tellBar('press again to replace ' + row.voiceId + ' — it is deleted only if it is ours and ' +
                'nobody else speaks with it');
        // ONLY THIS ARMING: a second press disarms and starts the clone, whose progress this must
        // not wipe when it fires mid-clone.
        const t = setTimeout(() => { if (armedUntil === mine) { disarm(); tellBar(''); } }, 4000);
        if (t && t.unref) t.unref();
        return;
      }
      disarm();
      await clone({ npcId: idKey, key: row.key || key, replace: true }, 're-cloning');
    }, tellBar);
    reclone.title = 'replaces ' + row.voiceId + ' with a clone of these lines — one more slot while ' +
                    'both exist, 6–11 s. It keeps its list: a cast voice stays cast.';
  }
  bar.append(barNote);
  if (lastClone && lastClone.npcId === idKey) {
    tellBar(lastClone.text);
    lastClone = null;
  }
  gameWrap.append(bar);
  refreshState();
}
