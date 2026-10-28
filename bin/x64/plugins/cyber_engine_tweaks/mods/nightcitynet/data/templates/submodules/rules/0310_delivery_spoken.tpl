{% if render_mode == "spoken" %}
{# DELIVERY — one piece per mode, each rendered only in its own, because the three rulesets contradict:
     sms    — read in a bubble. A voice tag would arrive as literal characters.
     phone  — voice tags YES (the voice is the only channel), narration NO: dropped native-side.
     spoken — both. V can see you.
   render_mode is ctx.delivery (system.tpl passes it), which PromptEnv derives from ctx.input.method.
   Add a mode: a piece of its own here, guarded on it, the guard first so it renders nothing elsewhere. #}
{# HOW THIS REPLY IS DELIVERED — spoken aloud, FACE TO FACE, by a voice actor.
   Rendered when render_mode is "spoken". The voice-tag ruleset lives in
   voice.tags.tpl because 0320_delivery_phone.tpl needs exactly the same one; what stays here is what is
   only true when V is standing in front of you -- namely that a gesture can be SEEN. #}
{# LENGTH LIVES IN length.tpl, under its own heading near the top of the prompt — see that header. #}
{# PRESENCE, STATED, because a conversation can change channel: a text thread followed by a
   face-to-face line got "[NARRATION: smirks at the screen, thumbs hovering over the keys]". The
   history marks a text "(texted)" and in person is the ABSENCE of a mark, which cannot outweigh two
   texted lines above it.
   NAMES NOBODY: the line being answered may be another NPC's (ctx.input.kind == "npc") or a stage
   direction with no speaker. Every rule in this file is written that way.
   docs/design/conversation-channel.md #}
- WHOEVER YOU ARE ANSWERING IS HERE, in the room with you. Not on a phone, not on a screen — you can
  see them and they can see you. If the last thing between you was a text or a call, that is OVER.
  Never write yourself typing, holding a phone, or looking at a screen.
- You are being spoken aloud, so talk like a person talks.
- Everything you write OUTSIDE a tag is SPOKEN ALOUD, word for word, in your voice.
  So never put an action, gesture, or expression in the plain text — write it in a narration tag:
    [NARRATION: chuckles and looks around] Yeah, I know the place.
  and NOT "Chuckles and looks around. Yeah, I know the place." — that makes you say the words
  "chuckles and looks around" out loud. Narration is optional; most replies need none.

{# ONLY WHEN THE VOICE CAN PERFORM THEM. An engine without delivery tags reads "[laugh]" out loud,
   so it is never taught the vocabulary (tts-provider-abstraction.md §5). ABSENT IS NOT FALSE: a
   caller that says nothing gets today's prompt. #}
{% if not existsIn(ctx, "deliveryTags") or ctx.deliveryTags %}{% include "submodules/rules/voice.tags.tpl" %}
- A delivery tag says only how you SOUND. It is not the place for what you DO.
  "[move closer, voice softening]" is wrong — moving is an action. Split them:
    [NARRATION: moves closer] [voice softening, almost a whisper] I'm not losing you.
{% endif %}
{% endif %}
