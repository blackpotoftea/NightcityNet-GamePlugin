{# WHO THEY ARE DOING IT WITH -- a squad routine's members, its step and what was said (squad-routines.md §7). #}
{# 0300_squad.tpl — what a squad member knows of their squad (docs/design/squad-routines.md §7). squad(npcId) answers
   natively (core/SquadPrompt, llm/PromptFunctions.h): the step's line with its target filled, who speaks, who leads,
   and the log since the step changed. Null outside a squad. Whitespace right after a tag is eaten, so the log
   arrives as one sentence (`sofar`) rather than a loop here. #}
{% if existsIn(ctx, "npcId") %}{% set squadRow = squad(ctx.npcId) %}{% else %}{% set squadRow = null %}{% endif %}
{% if squadRow != null %}
## Your squad
{% if squadRow.others == 0 %}You are dealing with this alone. {% else if squadRow.others == 1 %}You and one other are dealing with this together. {% else %}You and {{ squadRow.others }} others are dealing with this together. {% endif %}{{ squadRow.line }}
{% if squadRow.speaking %}You are doing the talking{% if squadRow.leader != "you" %}, as the nearest; {{ squadRow.leader }} leads the squad{% endif %}.
{% else %}{{ squadRow.speaker }} is doing the talking. You stay quiet unless you are spoken to, threatened, or they go down.
{% endif %}
{% if squadRow.sofar != "" %}So far: {{ squadRow.sofar }}
{% endif %}

{% endif %}
