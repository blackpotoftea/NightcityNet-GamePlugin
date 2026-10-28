{# The speaker's background, personality and speaking style: their bio, laid out by submodules/character_bio
   (context-port.md §6.10). The turn hands over its own sheet for it, keyed by its npcId, or "" when it has none. #}
{{ render_character_profile("full", default(ctx.npcId, "")) }}
