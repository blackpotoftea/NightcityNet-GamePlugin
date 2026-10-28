{# system.tpl — Main system prompt: persona + current situation + memory + rules + what they can do.
   Variables (see add-a-template.md):
     profile.*  — §4 character profile (name, backstory, personality, speaking_style,
                  available_actions, voice)
     ctx.*      — §2 game-state context (target, nearby, player, world, recentEvents)
     memory     — pre-rendered diary + recent conversation lines (string)
     user       — the player's current input text (used in user.tpl, not here)
   Tip: keep the rules block concise — long system prompts hurt latency and TTS.
   Each section is a folder of numbered pieces under submodules/, joined by render_subcomponent
   (context-port.md §6.9): a piece's last newline is dropped and the join puts one back.
   A verb's paragraph is its own file in actions/; a new verb is a new numbered file.
   JOHNNY'S OWN HALF: a sheet with "frame": "johnny" swaps persona through role for the johnny folder;
   rules and actions after the switch are shared. johnny-presence.md §6a. #}
{% if existsIn(profile, "frame") and profile.frame == "johnny" %}
{{ render_subcomponent("johnny", ctx.delivery) }}
{% else %}
{{ render_subcomponent("persona", ctx.delivery) }}
{{ render_subcomponent("situation", ctx.delivery) }}
{{ render_subcomponent("knowledge", ctx.delivery) }}
{{ render_subcomponent("role", ctx.delivery) }}
{% endif %}
{{ render_subcomponent("rules", ctx.delivery) }}


{{ render_subcomponent("actions", ctx.delivery) }}

