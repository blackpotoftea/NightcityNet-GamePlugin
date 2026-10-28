{# persona.gen.batch.user.tpl — several people standing where V opened the box, one sheet each
   (npc-persona-synthesis.md §4a). Same fields and the same FIXED / PERMANENT / TODAY split as
   persona.gen.user.tpl; `people` rows are PersonaForge::ObservationToJson. #}
Here are the people standing here, and everything a stranger could observe about each of them.
{% for p in people %}

=== npcId: {{ p.npcId }} ===
FIXED — already decided. Not observations to interpret; write from them, do not revise them:
- Name: {{ p.name }}
- Sex: {{ p.sex }}
- Their trade, what they visibly are: {{ p.role }}
{% if existsIn(p, "trade") and p.trade != "" %}
- What that trade is for: {{ p.trade }}
{% endif %}
{% if existsIn(p, "edu") and p.edu != "" %}
- How far they got in school: {{ p.edu }}
{% endif %}
{% if existsIn(p, "kin") and p.kin != "" %}
- The people in their life. Use these names when they come up; do not invent other named people:
{{ p.kin }}
{% endif %}
{% if existsIn(p, "colleagues") and p.colleagues != "" %}
- Standing here, already known to them: {{ p.colleagues }}
{% endif %}

PERMANENT — a fact about the person:
- How they carry themselves: {{ p.standing }}
- How they are dressed: {{ p.dress }}
- What they are wearing: {{ p.wearing }}
- Faction and record: {{ p.scan }}

TODAY — true this minute, not their life:
- Where they are: {{ p.where }}
- What they are doing: {{ p.doing }}
- Time and weather: {{ p.when }}

Dials: warmth {{ p.dice_warmth }}, guardedness {{ p.dice_guard }}, talkativeness {{ p.dice_talk }}, temper {{ p.dice_temper }}, luck {{ p.dice_luck }}
{% endfor %}

Write one sheet for each of them.
