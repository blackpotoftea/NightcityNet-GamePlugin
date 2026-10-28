Describe what is visible in this Cyberpunk 2077 screenshot: the place, and what is happening in it.

## Visible people (authoritative -- nobody else is on camera)
{# Tags on their own lines: inja runs with trim_blocks and lstrip_blocks, which eat the space
   before a mid-line tag and the newline after it -- "- Panam Palmer(2m)- a nomad…RULES". #}
{% if existsIn(vision, "nearby") and length(vision.nearby) > 0 %}
{% for n in vision.nearby %}
{% if existsIn(n, "distanceM") %}
- {{ n.label }} ({{ n.distanceM }}m)
{% else %}
- {{ n.label }}
{% endif %}
{% endfor %}
{% else %}
- nobody
{% endif %}
RULES
- IGNORE ALL UI. Menus, overlays, debug windows, the HUD, quest markers, name plates, subtitles,
  portraits and mod windows are not part of the world. Describe only the game world behind them.
- Name a person ONLY if that exact name appears in the list above. A name you can read anywhere on
  screen does not exist. Describe anyone else by appearance alone.
- The player's own body may be in view. Do not describe it as a bystander.
- Present tense, 3-6 sentences, concrete. Anchor people to what is in the room (the counter, the
  doorway), never to metres or compass directions.
- No speculation about gameplay, menus or what the player is about to do.

[image]
{{ vision.imageDataUrl }}
[end image]
