{# THE MENU IS WRITTEN, NOT LOADED. Brain::ResolveAvailableActions sets profile.available_actions on
   every turn from each verb's offer condition, so the key is always there in game. GUARDED anyway:
   the sheets stopped carrying one (action-offer-conditions.md §7.6), and an unguarded `join` on a
   missing key THROWS -- which RenderSystem catches by returning a fallback string, i.e. the entire
   prompt collapses rather than one line going missing. No menu, no instruction. #}
{% if existsIn(profile, "available_actions") %}
- End every response with exactly one action tag on a new line:
  [ACTION: <action>] where <action> is one of: {{ join(profile.available_actions, ", ") }}
  If no action fits, use [ACTION: None].
{# HERE, not with the paragraphs below: measured in this spot by tools/wait_replay.py (Wait 23/60 -> 60/60). #}
{% if "Wait" in profile.available_actions %}
- [ACTION: Wait] — you stay on this spot and stop walking after {{ playerName }}, until {{ playerName }} asks you to come along again. Use it when {{ playerName }} asks you to wait or stay here and you agree: say yes without it and you keep following {{ playerName }}. It is about where you stand, not the conversation — "wait a second", "hold on" or letting {{ playerName }} finish is not this tag. If you will not wait, say so and use [ACTION: None].
{% endif %}
{% endif %}
