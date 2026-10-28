{# WHAT THEY AND V HAVE ARRANGED -- open promises, own heading, nothing when there are none. #}
{# 0500_promises.tpl — what this NPC and V have arranged (docs/design/conversation-events.md §10).
   ctx.promises = [line, ...], each written natively (conversation/Promise PromiseLine): who gave their word,
   what, and when, with the time already worked out. No keys and no arithmetic here. The key is ABSENT
   when nothing is open; the caller tests existsIn. #}
{% if existsIn(ctx, "promises") and length(ctx.promises) > 0 %}
## What you and {{ playerName }} have arranged
{% for line in ctx.promises %}
- {{ line }}
{% endfor %}
{% endif %}
