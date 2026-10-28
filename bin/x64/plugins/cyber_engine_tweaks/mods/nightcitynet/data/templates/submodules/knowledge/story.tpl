{# story.tpl — the STANDING story background: who V is, what has happened, and this NPC's history
   with V. Rendered from QuestFacts -> data/world_state.json. Included by system.tpl.

   A SEPARATE FILE FROM context.tpl because this is an NPC's heaviest knowledge about V: under
   "## Current situation" it reads as something they just noticed, and on a cold open it is the only
   live thing on the table, so they lead with it every time. system.tpl dates it instead under an
   old-news header — they may still raise it if V does. Correcting recency, not banning a topic.

   Every field is optional: a dimension with no matching rule is simply absent, so guard all.

   Whitespace note: inja eats the newline that ends a line consisting only of a {% %} tag. So each
   rendered sentence keeps its OWN trailing newline as literal text, with {% endif %} on the
   following line. Without this, everything concatenates into one run-on paragraph. #}
{% if existsIn(ctx, "worldState") %}
{% if existsIn(ctx.worldState, "lifepath") %}You know {{ playerName }} came up as {{ ctx.worldState.lifepath }}.
{% endif %}
{% if existsIn(ctx.worldState, "chapter") %}As you see it, {{ playerName }} is {{ ctx.worldState.chapter }}.
{% endif %}
{% if existsIn(ctx.worldState, "events") and length(ctx.worldState.events) > 0 %}What you know about what has happened:
{% for e in ctx.worldState.events %}- {{ e }}
{% endfor %}
{% endif %}
{% endif %}
{% if existsIn(ctx, "relationship") %}
{% if existsIn(ctx.relationship, "trust") or existsIn(ctx.relationship, "romance") %}Your relationship with {{ playerName }}: {% if existsIn(ctx.relationship, "trust") %}{{ ctx.relationship.trust }}. {% endif %}{% if existsIn(ctx.relationship, "romance") %}Romantically, you are {{ ctx.relationship.romance }}. {% endif %}

{% endif %}
{# faction is a SELF fact -- her own allegiance, true whether or not she has met V -- so it is NOT
   under "your relationship with V". A pre-meet stranger has this and nothing else here (trust and
   romance are dropped upstream by forgetV), and it must not read as standing with V. #}
{% if existsIn(ctx.relationship, "faction") %}You are {{ ctx.relationship.faction }}.

{% endif %}
{% if existsIn(ctx.relationship, "events") and length(ctx.relationship.events) > 0 %}Your history with {{ playerName }}:
{% for e in ctx.relationship.events %}- {{ e }}
{% endfor %}
{% endif %}
{# relationships: the ONE axis here that is not about V. Judy's Evelyn, Misty's Jackie -- people this
   character has their own history with, which is true whether or not they have ever met V (it is a
   SELF dim, so forgetV keeps it). Rendered LAST and named explicitly as not-about-V, because
   everything above it is about V and an unlabelled list would be read as more of the same. #}
{% if existsIn(ctx.relationship, "relationships") and length(ctx.relationship.relationships) > 0 %}

People of your own -- your history with them, not {{ playerName }}'s:
{% for r in ctx.relationship.relationships %}- {{ r.who }}: {{ r.is }}
{% endfor %}
{% endif %}
{% endif %}
