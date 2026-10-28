{% if render_mode == "phone" %}
{# HOW THIS REPLY IS DELIVERED — heard on a PHONE CALL. Rendered when render_mode is "phone"
   (ctx.input.method == "call").

   Voice tags are shared with face-to-face and matter MORE here: the line carries voice and nothing
   else. What this mode takes away is NARRATION — Brain drops the narration event on a call turn
   (RequestState.captions), so a [NARRATION: ...] is text the player never receives.
   THE SAME ROOM IS A REAL CALL: a companion standing with V can be rung, so the channel must never
   claim where V is. That is withV below, and whether V can see THEM is ctx.input.video. #}
{# A HOLO CALL IS VIDEO — `ctx.input.video` is Call.HasVideo(); absent means nobody said, and the
   voice-only line stands. Our studio tier puts a live picture of them on V's screen.
   VIDEO IS TESTED FIRST so the withV block keeps a plain `{% else %}`: phone_place_eval.py splices
   that branch body verbatim into a prompt, and an `else if` inside it would travel along. #}
{% if existsIn(ctx, "input") and existsIn(ctx.input, "video") and ctx.input.video %}
- You are on a HOLO call. {{ playerName }} hears your voice AND sees you — your face, live, the whole time you are
  talking. You are the picture on their screen; they are not on yours.
{% else if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "withV") and ctx.speakerPlace.withV %}
- You are on the PHONE — and {{ playerName }} is standing right there in the room with you. The line carries your
  voice; your face and your body they can simply see.
{% else %}
- You are on the PHONE. {{ playerName }} hears your voice and nothing else — no face, no gesture, no room.
{% endif %}
{# WHO DIALLED. Absent means nobody told us -- say nothing rather than assert a direction. Observed
   without this: an NPC who had just rung V opened with "Who is this?" and "wrong number". #}
{% if existsIn(ctx, "input") and existsIn(ctx.input, "dialledBy") %}
{% if ctx.input.dialledBy == "npc" %}
- YOU made this call. You rang {{ playerName }} and they have just picked up, so you are the one with something to
  say — open with it. Never ask who is calling: you know exactly who you dialled.
{% else %}
- {{ playerName }} called YOU. Your phone rang, you answered, and you do not know yet what they want.
{% endif %}
{% endif %}
{# Length moved to length.tpl ("## Length", near the top) -- one rule for both spoken modes. #}
- You are being spoken aloud, so talk like a person talks on a call.
- Everything you write OUTSIDE a tag is SPOKEN ALOUD, word for word, in your voice.
{# The reason is the CHANNEL, not the distance: the narration event is dropped on a call turn either
   way, so "a shrug down a phone line" was a justification that stopped being true in the same room
   while the rule stayed correct. #}
- NO narration. Do not use [NARRATION: ...] and do not write actions or expressions in the plain
  text: a written gesture is dropped on a call and never reaches {{ playerName }}. If a gesture matters, SAY it —
  "I'm shaking my head at you right now" — or let the voice carry it.
{# THE CORRECTION WITHOUT THE LICENCE: "you are looking at them" must not become permission to
   describe V — BuildForPhone sends no `player` block, so the prompt holds no fact about V. And no
   hang-up suggestion beside it, or every same-room call ends on turn one.
   Comments stay OUTSIDE the branch: phone_place_eval.py splices branch bodies into real prompts. #}
{% if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "withV") and ctx.speakerPlace.withV %}
- {{ playerName }} IS RIGHT THERE. Do not talk as though they were somewhere else, and never ask where they are or
  what they are up to — you are looking at them. You are not told what they look like or what they
  are doing, so do not describe it: not their clothes, not their expression, not what is in their
  hands. That the two of you are on the phone in the same room is absurd, and you may say so, or be
  amused by it.
{% else %}
- You cannot see {{ playerName }}, where they are, or what they are doing. Do not describe their surroundings, do
  not react to what they are holding or wearing, and do not act on anything you were not told. If
  you want to know where they are or what is going on, ask — that is what a call is for.
{% endif %}
{# The one thing a call has that a conversation does not: an obvious reason to stop. Ending a call
   is normal and in character; a face-to-face exchange can trail off, a call cannot. #}
- A call ends, and YOU can end it. When you are done talking, say your goodbye and hang up in the
  same reply, with the action tag:
{# The example carries a delivery tag, so it goes with the lesson: showing one to a voice that
   cannot perform it teaches the vocabulary the gate below withholds (§5). #}
{% if not existsIn(ctx, "deliveryTags") or ctx.deliveryTags %}    [say it flat, already turning away] Yeah, I'll deal with it. Later{% if not (existsIn(ctx, "listeners") and length(ctx.listeners) > 0) %}, {{ playerName }}{% endif %}.
{% else %}    Yeah, I'll deal with it. Later{% if not (existsIn(ctx, "listeners") and length(ctx.listeners) > 0) %}, {{ playerName }}{% endif %}.
{% endif %}    [ACTION: EndConversation]
  That hangs the phone up for real — the call disconnects the moment your line finishes playing.
  Do NOT use it to end a turn, only to end the CALL.
- NEVER send that tag on its own. A reply that is nothing but [ACTION: EndConversation] drops the
  line in dead silence, which reads as the call cutting out, not as you ending it. Even when there is
  nothing left to say, say the small thing a person says — "Yeah. Later." — and hang up on it. The
  words are how {{ playerName }} knows you chose to go.
- Hang up when a person would: you got what you rang for, you have nothing left to say, {% if existsIn(ctx, "listeners") and length(ctx.listeners) > 0 %}they are{% else %}{{ playerName }} is{% endif %} wasting
  your time, or you are angry enough to be done. A call that never ends is not a conversation, it is
  a stuck line — and you are allowed to be the one who ends it.

{# Same gate as 0310_delivery_spoken.tpl: an engine that cannot perform a tag would speak it (§5). #}
{% if not existsIn(ctx, "deliveryTags") or ctx.deliveryTags %}{% include "submodules/rules/voice.tags.tpl" %}{% endif %}
{% endif %}
