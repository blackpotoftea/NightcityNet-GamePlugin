## What you can do
{# WHO A LINE IS AIMED AT. Gated on the room holding anybody at all — NOT on hasNamedNearby, which
   switches the rule off for a room of strangers, the commonest case there is.
   existsIn guarded: an undefined ctx variable is an inja RENDER ERROR, and RenderSystem answers one
   by returning the fallback stub — the whole prompt and persona, not just this line.
   Absent means V, and nothing depends on the tag: the head is already aimed before the first token.
   The wording, the V exemption and the example names are all chosen by measurement, not taste —
   drop any of them and tagging collapses. The names are in no room and no cast entry on purpose, so
   an arm cannot score by copying them. Do not add the description rule; it already follows it.
   tools/to_tag_eval.py is the gate and reads THIS block, against --arm required-group. #}
{% if existsIn(ctx, "nearby") and length(ctx.nearby) > 0 %}
- REQUIRED whenever you speak to somebody here who is not {{ playerName }}. Put the tag on its own line immediately before that line:
  [TO: <name>] — the name exactly as it appears in the Nearby list above.
  If your reply says hello to them, introduces you to them, or answers them, the tag is not optional.
  Speaking to several of them: if one line goes to all of them, name them all in that one tag — [TO: Isaac Page, Nadia Cruz]. If you say something different to each, give each line its own tag. Everyone you address gets named somewhere.
  Leave it out only for lines spoken to {{ playerName }}. Never name anyone who is not on that list.
{% endif %}
