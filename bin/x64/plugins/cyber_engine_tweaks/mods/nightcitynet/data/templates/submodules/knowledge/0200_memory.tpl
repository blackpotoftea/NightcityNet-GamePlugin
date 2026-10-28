
## What you remember about {{ playerName }}
{# An EMPTY memory store means "we have not spoken yet", NOT "I do not know you" — on a fresh save it
   always is empty. ctx.knownToNpc is true when the relationship facts give this NPC any standing
   with V, and is derived in InjaTemplater::KnowsV from the facts context.tpl renders above, so it
   cannot disagree with them.
   State what is true about the relationship; never script the line. An imperative here ("Greet V
   as...") fires on every memory-empty turn, which reads as the character being broken.
   `memory != ""` only decides whether this block prints. "Have we ever spoken" is NOT this block —
   the conversation lives in the message history now. See RenderInputs::hasConversation. #}
{% if memory != "" %}
{{ memory }}
{% endif %}
