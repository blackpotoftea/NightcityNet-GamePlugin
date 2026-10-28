{# profile.correct.user.tpl — the sheet as it stands and the player's words. See profile.correct.system.tpl. #}
The sheet of {{ name }}, as it stands:
{% for key, value in prose %}
## {{ key }}
{{ value }}
{% endfor %}

What the player says is true about {{ name }}:
{{ description }}

Correct the sheet.
