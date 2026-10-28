{# gm.events.tpl — WHAT HAS JUST HAPPENED, compact. Included by gm.system.tpl.
   Variables: gm.events[] = { who, text, kind, agoSec }, newest LAST.

   TYPES, NOT TRANSCRIPTS: this section answers who spoke last, who has been quiet, and whether
   something deserves an answer — all of it from WHO and WHEN. A transcript is paid every tick and
   buys nothing for a caller that never writes dialogue.

   THE KIND VOCABULARY IS THE STORE'S, not an invented one:
     dialogue_player  V spoke
     dialogue_npc     this NPC spoke
     dialogue_other   this NPC OVERHEARD somebody else's exchange
     action           Events.Emit
     timeskip         V slept / waited
   `gm` is the one addition — a line this loop itself caused, and without it the GM cannot tell a
   real exchange from its own echo, which is the nag. Never STORED: the reply row is `dialogue_npc`
   like any other, and the digest marks it on read (gm/GmDigest, the caused-line claim).
   There is no `bark` kind: DialogProbe drops every line whose speaker is not a named character in
   the room (saidByAPresentCharacter), so one can never reach this template.

   THE KINDS ARE PER-OWNER RELATIVE — the speaker's row is `dialogue_npc`, every witness's copy is
   `dialogue_other`. A digest is SCENE-level, so the builder dedupes by (actor, text, ts): measured
   fan-out is x2.1 average, x15 worst case, and undeduped the GM reads that line fifteen times.
   STRIP THE TAGS FIRST — stored text carries our delivery and [NARRATION: ...] markup verbatim, and
   those are instructions to the TTS, not things anybody said.
   AGE IS IN SECONDS AND ALWAYS RENDERED: the source buffers retain old un-attributed lines, so
   position is NOT a proxy for recency. docs/design/game-master.md §events[]. #}
{% if existsIn(gm, "events") and length(gm.events) > 0 %}
## Recent events
{# The trailing {{ "" }} is load-bearing: trim_blocks eats the newline after a block tag, so a line
   ENDING in {% endif %} runs into the next event. Ending on an expression keeps the break. #}
{% for e in gm.events %}
{# THE VERB CARRIES THE CHANNEL — "said" claims to have been in the room, which is this prompt's
   question. `e.channel` is "" (in person), "msg", "holocall" or "voiceline", guarded with existsIn
   because gm_probe's fixtures omit it. Spelled out twice: inja has no variable assignment. #}
- [{{ e.agoSec }}s ago] {% if e.kind == "dialogue_player" %}V {% if existsIn(e, "channel") and e.channel == "msg" %}texted{% else if existsIn(e, "channel") and e.channel == "holocall" %}said on a holocall{% else if existsIn(e, "channel") and e.channel == "voiceline" %}said on a voice line{% else %}said{% endif %}: "{{ e.text }}"{% else if e.kind == "dialogue_npc" or e.kind == "dialogue_other" %}{{ e.who }} {% if existsIn(e, "channel") and e.channel == "msg" %}texted{% else if existsIn(e, "channel") and e.channel == "holocall" %}said on a holocall{% else if existsIn(e, "channel") and e.channel == "voiceline" %}said on a voice line{% else %}said{% endif %}: "{{ e.text }}"{% else if e.kind == "gm" %}{{ e.who }} spoke because you prompted it: "{{ e.text }}"{% else %}{{ e.text }}{% endif %}{{ "" }}
{% endfor %}

{% else %}
## Recent events

Nothing has happened recently. The scene is quiet.

{% endif %}
