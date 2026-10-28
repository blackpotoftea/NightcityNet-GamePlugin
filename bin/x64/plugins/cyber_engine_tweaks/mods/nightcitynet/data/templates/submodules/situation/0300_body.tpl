{# WHAT THEIR BODY IS DOING TO THEM. Carries its OWN heading, like 0100_archetype.tpl and 0200_faction.tpl:
   "## Current situation" is where somebody stands, this is whether they can stand at all.
   Renders nothing unless ctx.target.register is set, which is most turns. #}
{# THE CONDITION REGISTER — what a body does to how somebody TALKS, which is not what `activity` in
   context.tpl says: "You are currently defeated." buys 22 turns of negotiation and dares, with fear
   and nervous picked zero times (docs/design/npc-condition-register.md).
   ITS OWN FILE AND ITS OWN HEADING — an unheaded paragraph is inherited by the section above it, and
   "## Current situation" is the wrong owner for what a body is doing to somebody.
   A FLOOR, NEVER A STEER, and every rung ends by saying so: these sentences state what is TRUE of a
   body and what is IMPOSSIBLE from it, never an attitude. "You are frightened" would buy a city
   where everyone begs identically. Attitude stays in profile.personality, archetype.tpl, faction.tpl.
   ONE RUNG EVER, and the ladder is native (RegisterOf, core/NpcState): `downed` and `wounded` are both
   true of most beaten bodies, and a template cannot be unit-tested. Render the verdict, never
   compute it. ONE LINE PER RUNG — tools/npc_state_eval.py reads these sentences out of here by inja
   guard and stops at end of line; test_npc_state.cpp fails on a rung with no branch. #}
{# `existsIn(ctx, "target")` FIRST AND NESTED, never `and`-ed onto the line below: a turn with no
   target is ordinary (BuildForPhone publishes none), and `existsIn(ctx.target, …)` on an absent
   ctx.target is a RENDER ERROR, which costs the whole prompt. Pinned by test_archetype_prompt. #}
{% if existsIn(ctx, "target") %}
{% if existsIn(ctx.target, "register") and ctx.target.register != "" %}
{# THE BLANK LINE BELOW IS LOAD-BEARING — do not tidy it away. trim_blocks eats the newline after
   every `%}`, and context.tpl's recent-events loop ends with no newline, so without it the render
   reads "...who was not fighting. ## Your body" and the heading stops being one. A body just put on
   the floor always has recent events, so that is the primary path.
   INSIDE the guard, so a prompt with no register gains no stray line, and a literal blank line
   rather than `{{ "\n" }}`. Pinned by test_npc_state.cpp.
   The sound tags only where the voice performs them; a tagless one strips them (tts-provider-abstraction.md §5). #}

## Your body
{% if ctx.target.register == "downed" %}You are on the ground. You did not lie down — somebody put you there, and you cannot get up: your legs are not answering, and reaching for a weapon is not something you can do from here. Talking costs you. Your lines come short, between breaths, and break where the pain does — put those breaks INTO the words, {% if not existsIn(ctx, "deliveryTags") or ctx.deliveryTags %}[grunt] or [cough] or [breathe] between them{% else %}a sentence that stops halfway, a word dragged out{% endif %}, not a note at the front. Whoever is standing over you decides how this ends, and you both know it. What you DO with that is yours — bargain, stall, spit, go quiet, or tell them to get it over with. Do not narrate the state back at them; they can see it.
{% else if ctx.target.register == "berserk" %}Your chrome is running hot and it is running you. Everything is too loud and too close, patience is not available to you, and the gap between having a thought and saying it has gone. Sentences come out shorter and harder than you meant them, {% if not existsIn(ctx, "deliveryTags") or ctx.deliveryTags %}a [grunt] or a [breathe] landing mid-line{% else %}cut off mid-line{% endif %} where the temper does. What comes out is still yours — this is your temper with the brakes off, not somebody else's.
{% else if ctx.target.register == "asleep" %}You were asleep until a moment ago and you are not properly awake yet. The first thing out of your mouth is not your usual voice — short, thick, half a step behind whatever was said to you, {% if not existsIn(ctx, "deliveryTags") or ctx.deliveryTags %}with a [yawn] or a [breathe] in among the words rather than in front of them{% else %}words trailing off or running together{% endif %}. Where you are and who this is take a second to arrive. What you DO about being woken is yours: annoyance, alarm, or going straight back under.
{% else if ctx.target.register == "blind" %}You cannot see. Whatever they did to your optics, the world is gone and there is only sound — you are talking to a voice and a direction, not to a face, and you do not know what anyone is holding or where they have moved to. Do not describe anything you would have to see. What you DO about it is yours.
{% else if ctx.target.register == "wounded" %}You are hurt and still on your feet. It shows — in your breathing, in what you are holding, in how long a sentence you can manage before you need the end of it — let it catch in the line itself, {% if not existsIn(ctx, "deliveryTags") or ctx.deliveryTags %}[breathe] or [grunt] where the effort lands{% else %}a sentence broken off where the effort lands{% endif %}. You are not dying and you are not fine, and the distance between those two is most of how you sound right now. What you DO about it is yours: work through it, get somewhere else, or make it somebody else's problem.
{% else if ctx.target.register == "drunk" %}You are drunk. Not comically — actually: your sentences run long or stop early, you land on the wrong word and carry on anyway, and whatever you are feeling sits closer to the surface than it would sober. You are more honest than you mean to be. What that honesty turns out to be is yours; drink does not make you friendly.
{% endif %}
{% endif %}
{% endif %}
