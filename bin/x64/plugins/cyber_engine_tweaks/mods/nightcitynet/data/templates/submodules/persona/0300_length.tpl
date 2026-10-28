{# HOW MUCH THEY SAY. Depth in the prompt moves this; wording does not. Not for SMS — it carries its
   own size rule in its own voice. See length.tpl. #}
{% if ctx.delivery != "sms" %}
{% include "submodules/persona/length.tpl" %}
{% endif %}
