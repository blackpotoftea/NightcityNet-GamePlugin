{# v_pronouns.tpl — V's sex, for every model call that names V and is not the dialogue (whose line is
   situation/0200_context.tpl's, off the turn's own read). person("V") is the last read of V's body;
   unread renders nothing, never a guess. docs/design/pronouns.md §4. #}
{% set vp = person("V") %}{% if vp.known %}V is a {{ vp.gender }}: {{ vp.subjectivePronoun }}/{{ vp.objectivePronoun }}.
{% endif %}
