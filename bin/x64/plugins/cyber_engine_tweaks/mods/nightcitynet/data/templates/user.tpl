{# user.tpl — wraps the player's text into the user message.
   Variables: user (string) — the player's text. ctx.playerNamed, ctx.knowsVName (bool).
   ctx.input.kind ("npc" | "direction" | absent = V) and ctx.input.actor (the speaker's name).
   ctx.channelNote (string, "" in person) — set by InjaTemplater beside ctx.delivery.

   MUST MATCH Brain's SpeakerHead, both halves — "<speaker> -> <addressee>: ", `you` for this NPC.
   The history names V on every one of V's turns (kVoiceOfV) because the `user` role carries both V
   talking TO this NPC and other people talking NEAR them, so the live turn has to match or it reads
   as one more anonymous voice. A bare "V: " matches no form in system.tpl's legend and reads
   closest to `(nearby)` — a licence to ignore the one line aimed at this NPC. The NPC's own turns
   stay unlabelled: a name in front of them teaches the model to emit it, and the TTS reads it out.

   V IS NOT THE ONLY SPEAKER: read ctx.input, or every NPC line arrives as "Stranger -> you:" and
   every stage direction as V saying it aloud.
   A DIRECTION HAS NO SPEAKER and gets no head and no note — nobody said it, so there is no wire it
   came down and no name that would not be a lie. kind="npc" with no actor lands there too, matching
   Brain.cpp's own downgrade: a speaker we cannot name is not guessed at.
   THE CHANNEL IS A NOTE, NOT A BRANCH — after the head, where Brain's history puts it
   (docs/design/conversation-channel.md). An SMS carve-out replacing the head makes the live line
   the odd one out in its own thread.
   GUARDED with existsIn though InjaTemplater always sets it: a missing key is a RENDER ERROR, and
   RenderSystem answers one by swapping the whole prompt for the fallback stub. #}
{% if existsIn(ctx, "input") and existsIn(ctx.input, "kind") and ctx.input.kind == "npc" and existsIn(ctx.input, "actor") and ctx.input.actor != "" %}{{ ctx.input.actor }} -> you: {% if existsIn(ctx, "channelNote") %}{{ ctx.channelNote }}{% endif %}{{ user }}{% else if existsIn(ctx, "input") and existsIn(ctx.input, "kind") and (ctx.input.kind == "direction" or ctx.input.kind == "npc") %}(stage direction) {{ user }}{% else if ctx.playerNamed or ctx.knowsVName %}{{ playerName }} -> you: {% if existsIn(ctx, "channelNote") %}{{ ctx.channelNote }}{% endif %}{{ user }}{% else %}Stranger -> you: {% if existsIn(ctx, "channelNote") %}{{ ctx.channelNote }}{% endif %}{{ user }}{% endif %}
