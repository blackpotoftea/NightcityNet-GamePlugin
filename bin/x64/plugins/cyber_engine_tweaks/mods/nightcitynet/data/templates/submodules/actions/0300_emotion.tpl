{# WHAT THEY ARE FEELING, one word — this DRIVES THE FACE (FacialRuntime::TriggerEmotion / NudgeMood
   via the `emotion` event).
   Asked for FIRST but never relied on: leading, it is captured on the first streamed chunk
   (SpeechSplitter::Feed) and the face is set before they speak; models trail it anyway, and a
   trailing tag drives the face at that point with the sustain held open until the audio ends.
   ONE tag per reply, not per sentence — a per-sentence stream is an untested rapid retrigger.
   The vocabulary is the FACE'S: the clip names in data/facial/emotions/*.ncnemo. A friendlier list
   would need a translation table and a second vocabulary to drift from this one.
   The body states (pain, exertion, unconscious, dead, sex) stay in the list because the face can
   play them; the runtime ignores one named in dialogue — the world sets those. #}
- BEGIN every response with exactly one emotion tag, on its own line, before any words you speak — it is how you LOOK as you say it, so it has to come before the line, not after:
  [EMOTION: <emotion>] — one of: aggression, anger, dead, disappointed, disgust, disinterested, exertion, fear, happy, interested, joy, nervous, neutral, pain, sadness, sex, surprise, tiredness, unconscious
  Pick the one that actually fits the line. Most conversation is neutral, interested, or happy; reach for the extremes only when the moment is one. The body states (pain, exertion, unconscious, dead) are for when they are literally true, not for emphasis.
