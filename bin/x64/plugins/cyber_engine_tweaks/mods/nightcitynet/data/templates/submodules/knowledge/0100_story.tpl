
{# STANDING BACKGROUND — the NPC's heaviest facts about V, deliberately NOT under "## Current
   situation": filed as news, old knowledge becomes the opening line of every cold open.
   Dated, not censored — they may still raise it, it is just no longer the freshest thing.
   ctx.hasStory / ctx.knownToNpc are derived in InjaTemplater from the facts story.tpl renders, so
   this heading cannot open an empty block or claim a history the facts do not support. #}
{% if ctx.hasStory %}
## What you already know (OLD news — not something you just found out)
Everything in this section you have known for a long time. It is the backdrop to your life, not
today's news, and it is not a conversation opener. Do not lead with it and do not recite it back at
{{ playerName }}{% if ctx.knownToNpc %} — {{ playerName }} was there for most of it{% endif %}. Raise it only if {{ playerName }} does, or if this moment genuinely earns it.
{% include "submodules/knowledge/story.tpl" %}
{% endif %}
