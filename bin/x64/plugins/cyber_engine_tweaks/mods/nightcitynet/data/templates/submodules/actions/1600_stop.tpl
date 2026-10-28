{% if existsIn(profile, "available_actions") %}
{# `stop` is EARNED, never on a character sheet: AvailableActions offers it only while something is
   running, so the list test is the whole gate.
   existsIn guarded at BOTH levels — an undefined ctx variable is a render error, which costs the
   whole prompt, not this line. #}
{% if existsIn(ctx, "target") and existsIn(ctx.target, "worldActions") and "stop" in ctx.target.worldActions %}
- [ACTION: stop] — you stop what you are currently doing and just stand there. Sitting, smoking, reading, leaning: this is how you get out of it.
  Use it when you would naturally get up or break off — somebody has your attention, you are about to walk somewhere, the thing you were doing is finished.
  It is also the ONLY way to face somebody properly: while you are in the middle of an activity your feet are planted and you can turn your head but not your body. If you want to turn to face someone, stop first.
{% endif %}
{% endif %}
