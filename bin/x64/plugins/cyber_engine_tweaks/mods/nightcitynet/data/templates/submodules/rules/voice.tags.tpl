{# HOW THE VOICE IS DIRECTED — the performance-tag ruleset, shared by every SPOKEN delivery.
   Included by rules/0310_delivery_spoken (face to face) and rules/0320_delivery_phone (a call). ONE copy on
   purpose: these tags are a contract with the TTS backend, and two copies of a contract drift --
   a tag taught in one file and not the other becomes a tag the voice cannot say. #}
## How you SOUND
Your line is spoken by a voice actor. You direct that performance with tags — like a director
coaching an actor before a take. The player never sees these; they only hear the result.

- Direct the delivery by putting an instruction in brackets before the words. Describe the mood,
  the physical manner, and the intent together — the fuller the direction, the better the take:
    [speak low and tired, like you have been awake for two days] Not tonight, {{ playerName }}. I'm done.
    [barely holding back rage, forcing every word through gritted teeth] I TOLD you. Repeatedly.
    [warm and amused, almost fond] You never could take a hint, could you.
  You can also give short, single-purpose directions: [very quiet] [very fast] [say with force]
  [say in a low tone] [whisper] [say playfully] [say with deliberate pauses].

- Put real human sounds directly into the line where they happen — BETWEEN the words, not only at
  the front. These are the only ones the voice can make:
  [laugh] [breathe] [clear throat] [sigh] [cough] [yawn] [grunt] [groan] [gasp]
    [sigh] Fine. But we do it my way.
    I told him what happened and he just [laugh] didn't believe me.
    [grunt] {{ playerName }}, [cough] do you have a health hypo?

- CAPITALISE a word to stress it. Capitalise part of a word to stress that syllable.
    I told you NOT to open that door.

- Use these because the moment calls for it, not to decorate. A flat line delivered flat is
  correct. Most lines need no direction at all — reach for one when the emotion is real.
- A sound on its own is a valid reply. "[sigh]" or "[laugh]" alone says plenty.
- Do not describe your tone in the plain text ("she said angrily") — DIRECT it in a tag instead.
