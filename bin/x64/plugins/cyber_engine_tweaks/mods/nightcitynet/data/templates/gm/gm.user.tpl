{# gm.user.tpl — THE SCENE, and the only part that changes between ticks.
   Rendered by GameMaster::Consider alongside gm.system.tpl.
   Variables: `gm` = the digest built natively (gm/GmDigest) on the game thread.
              Schema in docs/design/game-master.md §"The digest".

   EVERYTHING VARIABLE LIVES HERE and nothing variable in gm.system.tpl — see that file's header.
   EVERY OPTIONAL FIELD IS GUARDED: a digest is assembled from ~8 sources, any of which can decline
   to answer, and a missing guard renders "None" or a blank line into the prompt as if it were a
   fact. Unreadable is not false — signals rule 1. #}
{% if existsIn(gm, "world") %}
## The scene

{# EVERY FIELD GUARDED, not just the object: `world` existing does not mean `world.timeOfDay` does,
   and inja's "variable not found" kills the whole call rather than dropping a clause. #}
{% if existsIn(gm.world, "timeOfDay") %}It is {{ gm.world.timeOfDay }}{% if existsIn(gm.world, "dayPart") %}{{ " (" }}{{ gm.world.dayPart }}{{ ")" }}{% endif %}{% if existsIn(gm.world, "location") and gm.world.location != "" and gm.world.location != "unknown" %}{{ " in " }}{{ gm.world.location }}{% endif %}.
{% else if existsIn(gm.world, "location") and gm.world.location != "" %}You are in {{ gm.world.location }}.
{% endif %}
{% if existsIn(gm.world, "isPlayerHome") and gm.world.isPlayerHome %}This is V's own home; anyone here is a guest in it.
{% endif %}
{% if existsIn(gm.world, "playerActivity") and gm.world.playerActivity != "" %}V is {{ gm.world.playerActivity }}.
{% endif %}
{% endif %}
{% if existsIn(gm, "silence") and existsIn(gm.silence, "lastTurnSec") %}Nobody has spoken to V for {{ gm.silence.lastTurnSec }} seconds.
{% endif %}
{# THE GM'S OWN PACING. "Should anything happen now" is unanswerable without it: 40 seconds since the
   last nudge and 40 minutes are different questions with the same roster. #}
{% if existsIn(gm, "silence") and existsIn(gm.silence, "lastGmActSec") %}You last had somebody act {{ gm.silence.lastGmActSec }} seconds ago.
{% endif %}

{% include "gm/gm.events.tpl" %}
{% if existsIn(gm, "recentTopics") and length(gm.recentTopics) > 0 %}
## You have recently had people talk about

{% for t in gm.recentTopics %}
- {{ t.topic }} ({{ t.agoSec }}s ago)
{% endfor %}

Do not choose any of these again, or a rephrasing of one. Somebody who keeps returning to the same
observation is not a person with an interest; they are a stuck record.

{% endif %}
## Who is here
{% if existsIn(gm, "candidates") and length(gm.candidates) > 0 %}

{% for c in gm.candidates %}
{% set cp = person(c.npcId) %}
- **{{ c.name }}** (id `{{ c.npcId }}`{% if cp.known %}{{ ", " }}{{ cp.gender }}{% endif %}{% if existsIn(c, "present") and not c.present %}, not physically here{% else if existsIn(c, "distanceM") %}, {{ c.distanceM }}m away{% endif %})
{# NO INDENT SURVIVES: the engine trims every line (context-port.md D15), so a person's rows belong to
   them by order alone. ONLY A PERSON OPENS WITH "- "; a row nested under them opens with "· ", or it
   reads as the next person. tools/gm_probe.py renders with jinja2 and cannot see the trim;
   native/tests/test_gm_prompt.cpp renders through the real engine. #}
{# Their gloss: their bio's one line (context-port.md §6.10 5d), for a body the scan read. #}
{% if existsIn(c, "bio") and c.bio %}{% set gloss = render_character_profile("short_inline", c.npcId) %}{% if gloss != "" %}{{ "  " }}{{ gloss }}
{% endif %}{% endif %}
{% if existsIn(c, "activity") and c.activity != "" %}{{ "  " }}Currently {{ c.activity }}{% if existsIn(c, "stateSinceSec") %}, for {{ c.stateSinceSec }}s{% endif %}.
{% endif %}
{# THE ONLY HISTORY IN THE DIGEST: the scene window is fifteen game-minutes, so `interactions` is how
   a twelve-hour relationship reaches a prompt that cannot see past the last quarter of an hour. #}
{% if existsIn(c, "familiarity") %}{{ "  " }}To V: {{ c.familiarity }}{% if existsIn(c, "sentiment") and c.sentiment != "" %}, {{ c.sentiment }}{% endif %}{% if existsIn(c, "lover") and c.lover %}, lovers{% endif %}{% if existsIn(c, "interactions") %}{{ " -- " }}{{ c.interactions }} conversations so far{% endif %}.
{% endif %}
{# ON THE CLOCK (engagement.md). Beside the rung, not instead of it: a hired stranger is still a
   stranger, but V has bought their time and that is why they are here. #}
{% if existsIn(c, "hired") %}{{ "  " }}V has paid for their time: {{ c.hired.termText }}{% if existsIn(c.hired, "untilText") and c.hired.untilText != "" %}, until {{ c.hired.untilText }}{% endif %}{% if existsIn(c.hired, "sells") and c.hired.sells != "" %}{{ " -- " }}what V bought: {{ c.hired.sells }}{% endif %}. They stay with V and take V's lead until then.
{% endif %}
{% if existsIn(c, "lastSpokeSec") %}{{ "  " }}Last spoke {{ c.lastSpokeSec }}s ago.
{% endif %}
{# EVERYTHING THAT HAPPENED BEFORE THE WINDOW. "Recent events" is fifteen GAME minutes wide and empty
   after a save-load, which makes a twelve-hour companion read as a stranger — and the loop then
   answers `None`, correctly, on the evidence in front of it.
   The rolling summary (IMemoryStore::MemoryView::summary), attached by GameMaster::AttachHistory.
   Chronological, not retrieved: silence is the input, so there is no query. Absent for a stranger. #}
{% if existsIn(c, "summary") and c.summary != "" %}{{ "  " }}What has passed between them and V: {{ c.summary }}
{% endif %}
{# A CUE'S SUBJECT ONLY (rtti/GmCueContext.cpp, reach-wake.md §2.7): the authored story their own turn
   reads, so a topic comes out of who they are to V, not out of one quoted line. Their words: "you" is them. #}
{% if existsIn(c, "trust") or existsIn(c, "romance") %}{{ "  " }}What they are to V, in their words ("you" is them): {% if existsIn(c, "trust") %}{{ c.trust }}{% endif %}{% if existsIn(c, "trust") and existsIn(c, "romance") %}{{ "; " }}{% endif %}{% if existsIn(c, "romance") %}romantically {{ c.romance }}{% endif %}{{ "" }}
{% endif %}
{% if existsIn(c, "history") and length(c.history) > 0 %}{{ "  " }}Their history with V, in their words:
{% for h in c.history %}{{ "    · " }}{{ h }}{{ "" }}
{% endfor %}
{% endif %}
{% if existsIn(c, "openJobs") and length(c.openJobs) > 0 %}{{ "  " }}Jobs of theirs V has open now: {{ join(c.openJobs, ", ") }}
{% endif %}
{# THEY OWE V (job-context.md §3.4): a payout for work V already did -- not a job V owes them. #}
{% if existsIn(c, "owedToV") and length(c.owedToV) > 0 %}{% for o in c.owedToV %}{{ "  " }}They owe V, in their words ("you" is them): {{ o.name }} -- payment for {{ o.for }}{% if o.reward != "" %}{{ " (promised: " }}{{ o.reward }}{{ ")" }}{% endif %}{% if existsIn(o, "step") %}{{ "; V's next step: " }}{{ o.step }}{% endif %}{{ "\n" }}{% endfor %}
{% endif %}
{% if existsIn(c, "doneJobs") and length(c.doneJobs) > 0 %}{{ "  " }}Jobs of theirs V finished lately: {% for j in c.doneJobs %}{% if not loop.is_first %}{{ ", " }}{% endif %}{{ j.name }}{% if existsIn(j, "agoDays") %}{{ " (" }}{{ j.agoDays }}{{ " days ago)" }}{% endif %}{% endfor %}{{ "" }}
{% endif %}
{% if existsIn(c, "sleptThrough") %}{{ "  " }}{% if c.sleptThrough.kind == "call" %}{{ c.sleptThrough.withName }} rang them at {{ c.sleptThrough.at }} while they slept; they have just seen the missed call.{% else %}{{ c.sleptThrough.withName }} texted them at {{ c.sleptThrough.at }} while they slept: "{{ c.sleptThrough.said }}". They have just read it.{% endif %}{{ "" }}
{% endif %}
{% if existsIn(c, "interjectsWhen") and c.interjectsWhen != "" %}{{ "  " }}Speaks up when: {{ c.interjectsWhen }}
{% endif %}
{% if existsIn(c, "wants") and length(c.wants) > 0 %}
{# The trailing {{ "" }} was inja's trim_blocks rule; the engine has none (D15), so it is harmless now. #}
{% for w in c.wants %}{{ "  " }}Already raised "{{ w.intent }}" {{ w.agoSec }}s ago{% if existsIn(w, "outcome") and w.outcome == "no" %} — V said no. Do not raise it again.{% else %} — still unanswered.{% endif %}{{ "" }}
{% endfor %}
{% endif %}
{# WHO IS CLOSE ENOUGH TO TALK TO — not derivable from the distances above, which are from V: two
   people both "20m away" may be together or forty metres apart.
   GUARDED ON EXISTENCE, NOT EMPTINESS. A body whose position could not be read carries no key, and
   "nobody" there forbids an exchange for a reason we never established. An empty list IS rendered:
   "measured, and nobody is in earshot" is a fact worth having. #}
{% if existsIn(c, "canHear") %}{{ "  " }}Close enough to talk to: {% if length(c.canHear) > 0 %}{{ join(c.canHear, ", ") }}{% else %}nobody — anyone they addressed would be shouting across the street{% endif %}{{ "" }}
{% endif %}
  Can: {{ join(c.can, ", ") }}
{% endfor %}
{% else %}

Nobody is available to act.
{% endif %}

## What you may choose
{% if existsIn(gm, "acts") and length(gm.acts) > 0 %}

{% for a in gm.acts %}
{# The spaces before PARAMS and the em-dash are expressions: under inja's lstrip both were eaten
   ("`Speak`PARAMS: {…}— somebody…"); test_gm_prompt holds them through the engine. #}
- `{{ a.name }}`{% if existsIn(a, "params") and a.params != "" %}{{ " " }}PARAMS: {{ a.params }}{% endif %}{{ " — " }}{{ a.desc }}
{% endfor %}
{% endif %}
- `None` — nothing should happen right now. This is the usual answer.
{# The debug panel's scenario only (debug/panels/Gm.lua -> AskNow): the loop never sets it, so an
   ordinary tick renders byte-for-byte as before and still caches.
   LAST on purpose — it narrows a choice the policy above has framed, and cannot grant permission:
   `can[]` is still the gate, so the worst a bad directive buys is `None`. #}
{% if existsIn(gm, "directive") and gm.directive != "" %}

## For this one decision

{{ gm.directive }}
{% endif %}
{# A CUE (gm-event-cue.md §3): what just happened to one person on the roster, in the words they now
   remember. Absent on an ordinary tick, so that prompt renders byte-for-byte as before. Same rule as
   the directive: it says why to look, and `can[]` still decides what they may do.
   "JUST NOW", never the seconds, and no nudge towards None. Measured 2026-10-03 on the logged prompt:
   "9s ago ... or nothing, which is often right" answered None 4/4 -- read as news already settled --
   and this wording answered Text 6/6. A cue is fresh by construction; agoSec stays in the digest. #}
{% if existsIn(gm, "cue") %}

## What just happened to {{ gm.cue.name }}

Just now — as {{ gm.cue.name }} remembers it: "{{ gm.cue.line }}"

Decide whether {{ gm.cue.name }} does something about it now.
{% endif %}
{% include "shared/v_pronouns.tpl" %}

Decide what should happen now, if anything. Reply with exactly one line beginning `ACTION:`.
