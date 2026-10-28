{% if existsIn(profile, "available_actions") %}
{# A VERB WITH NO ARGUMENT here: framing, expression, clothes and the words beside the picture are a
   second call against selfie.system.tpl. This prompt answers one thing — is a photograph the answer.
   It still needs to know what the picture can be OF, because it writes the reply beside it: the
   camera is a lit studio, not the room they are in, so "here's me at the track" contradicts a frame
   showing a grey wall. #}
{% if "Selfie" in profile.available_actions %}
- [ACTION: Selfie] — you send {{ playerName }} a photo of yourself. It arrives as its own message, right after this one.
  It is a PORTRAIT — you, against a plain lit background. Not the place you are in, not what you are looking at, not anything else you could point a camera at. So it answers "what do you look like", "what are you wearing", "send me a pic" — never "where are you" or "show me that", and your reply must not describe a setting the picture does not have.
  Only when a photograph is genuinely the answer, or {{ playerName }} asked for one. Unprompted, twice in a conversation, it reads as a bot rather than a person.
{% endif %}
{% endif %}
