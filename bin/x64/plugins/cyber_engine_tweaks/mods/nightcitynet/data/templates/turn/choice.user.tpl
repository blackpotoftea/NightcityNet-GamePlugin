{# choice.user.tpl — the menu, the scene and V's words. Variable: `c` = { speaker, lines: [{who, text}],
   rows: [{n, caption, type}], said }. #}
{% if c.speaker != "" %}V is talking to {{ c.speaker }}.
{% endif %}{% if length(c.lines) > 0 %}
What was just said:
{% for l in c.lines %}{{ l.who }}: "{{ l.text }}"
{% endfor %}{% endif %}
The choices:
{% for r in c.rows %}{{ r.n }}. {% if r.type != "" %}[{{ r.type }}] {% endif %}{{ r.caption }}
{% endfor %}
V said: "{{ c.said }}"
