{# resolve.user.tpl — THE ONE DECISION, and the only part that changes between calls.
   Rendered by ActionResolver::Resolve alongside resolve.system.tpl.
   Variable: `p` = the packet ActionArgs.lua built (cet/npc/ActionArgs.lua §"the packet").

   EVERY OPTIONAL FIELD IS GUARDED: the packet comes from ~6 Lua sources, any of which can decline to
   answer, and an unguarded field renders a blank line or "None" as if it were a fact.
   THE IDS ARE SHOWN because the contract asks for one back; the LABELS are what the model ranks on.
   Labels alone force prose we would then have to fuzzy-match to an id. #}
## Who is deciding

{% if existsIn(p, "actor") %}
{% if existsIn(p.actor, "name") and p.actor.name != "" %}{{ p.actor.name }}{% else %}Someone{% endif %}{% if existsIn(p.actor, "gloss") and p.actor.gloss != "" %}{{ " — " }}{{ p.actor.gloss }}{% endif %}.
{% if existsIn(p.actor, "npcId") and p.actor.npcId != "" %}{% set who = person(p.actor.npcId) %}{% if who.known %}A {{ who.gender }}: {{ who.subjectivePronoun }}/{{ who.objectivePronoun }}.
{% endif %}{% endif %}
{% if existsIn(p.actor, "role") and p.actor.role != "" %}They are {{ p.actor.role }}.
{% endif %}
{% if existsIn(p.actor, "standing") and p.actor.standing != "" %}{{ p.actor.standing }}.
{% endif %}
{% if existsIn(p.actor, "doing") and p.actor.doing != "" %}Right now they are {{ p.actor.doing }}.
{% endif %}
{% if existsIn(p.actor, "wearing") and p.actor.wearing != "" %}Wearing {{ p.actor.wearing }}.
{% endif %}
{% else %}
A stranger — nothing was readable about them.
{% endif %}
{% if existsIn(p, "partnerName") and p.partnerName != "" %}
For every option label below, **you** means the person deciding above, and **them** means
**{{ p.partnerName }}**. In V's quoted request, "you" also addresses the person deciding above.
{% endif %}
{% include "shared/v_pronouns.tpl" %}
{% if existsIn(p, "rel") and existsIn(p.rel, "familiarity") and p.rel.familiarity != "" %}
To V they are {{ p.rel.familiarity }}{% if existsIn(p.rel, "sentiment") and p.rel.sentiment != "" %}, {{ p.rel.sentiment }}{% endif %}{% if existsIn(p.rel, "lover") and p.rel.lover %}, and lovers{% endif %}.
{% endif %}

## Where they are
{% if existsIn(p, "scene") %}
{% if existsIn(p.scene, "where") and p.scene.where != "" %}
{{ p.scene.where }}{% if existsIn(p.scene, "when") and p.scene.when != "" %}, {{ p.scene.when }}{% endif %}.
{% else if existsIn(p.scene, "when") and p.scene.when != "" %}
{{ p.scene.when }}.
{% endif %}
{% if existsIn(p.scene, "indoors") %}{% if p.scene.indoors %}Indoors.{% else %}Outdoors, in the street.{% endif %}
{% endif %}
{% if existsIn(p.scene, "company") and p.scene.company != "" %}{{ p.scene.company }}.
{% endif %}
{# `nearby` -- what furniture is in arm's reach -- was referenced here and never sent, because nothing
   cheap can answer it: the spot scan that could is inside AnimLibrary.Perform and costs two spatial
   queries. Removed rather than left as a guarded line that can only ever render nothing. Every other
   field in this file IS sent (ActionArgs.Perceive); if you add one here, wire it there in the same
   change or it becomes this again. #}
{% else %}
Nothing was readable about the place.
{% endif %}

{# THE TURNS BEFORE THIS ONE. A person is often named a beat before the action that reaches them
   ("Rick? Yeah, I know a badge" ... "Fine, I'll call him"); the line the action fired on says
   nothing about who Rick is. Oldest first; the live line and V's ask follow below. #}
{% if existsIn(p, "recent") and length(p.recent) > 0 %}
## The conversation just before

{% for r in p.recent %}{{ r.who }}: "{{ r.text }}"
{% endfor %}

{% endif %}
{# V'S REQUEST AND THE CHARACTER'S ANSWER ARE DIFFERENT EVIDENCE. Keeping them separate prevents a
   vague acceptance ("sit back") from erasing the concrete act V actually requested. #}
{% if existsIn(p, "playerLine") and p.playerLine != "" %}
## What V asked

"{{ p.playerLine }}"

{% endif %}
{# THE LINE THEY JUST SAID. Their own justification, in their own words -- the one thing this call has
   that the world does not, and the reason a hint never has to be matched against an id. #}
{% if existsIn(p, "line") and p.line != "" %}
## What they just said

"{{ p.line }}"

{% endif %}
## What they are doing

{# set_lstrip_blocks EATS THE SPACE AFTER `%}` -- so a literal " — " here renders as "**eat**— eat
   something", and " (" below as "a slice of pizza(cheap...)". gm.user.tpl:53-65 documents this as
   measured and shipped; opening with an EXPRESSION is the fix it already uses. The trailing {{ "" }}
   in the loop below shows the same rule applied to the other end of the line. #}
They are about to **{{ p.verb }}**{% if existsIn(p, "verbDesc") and p.verbDesc != "" %}{{ " — " }}{{ p.verbDesc }}{% endif %}.
{% if existsIn(p, "hint") and p.hint != "" %}
They asked for something specific: **{{ p.hint }}**. Treat that as what they want, not as a menu
entry — pick the listed option closest to it, and decline if none of them is close.
{% endif %}

## The options

{% for c in p.candidates %}
- `{{ c.id }}` — {{ c.label }}{% if existsIn(c, "hint") and c.hint != "" %}{{ " (" }}{{ c.hint }}{{ ")" }}{% endif %}{{ "" }}
{% endfor %}

Pick one, or `null`. Reply with the JSON object and nothing else.
