{# addressee.system.tpl — WHO WAS THAT LINE SPOKEN TO, when the model wrote no [TO:] tag.
   Rendered by AddresseeResolver::Resolve on llm.addressee_model (empty falls back to
   background_model), behind `addressee.classifier` -- which ships OFF, because this is the one
   thing here that can make an NPC speak who was not going to. Off the reply path: the call is
   spawned, `done` does not wait for it, and its answer arrives as an `addressee` event keyed on the
   PERSON. Design: docs/design/addressee-resolution.md.

   NOTHING VARIABLE MAY ENTER THIS FILE — same rule and same reason as gm.system.tpl and
   resolve.system.tpl: a byte-identical prefix caches, an interleaved one does not. The roster and
   the conversation live in addressee.user.tpl.

   THIS WORDING IS MEASURED, NOT WRITTEN — tools/next_speaker_eval.py is the gate, and every arm it
   beat is still in that file:
     addressee+v  (this)                        41/42 by the eval's parser, 42/42 through the game's
     addressee    (minus the V clause)          38/42 — answers "V", which is not a candidate
     next-speaker ("who should speak next")     32/42 — barges on every temptation scene

   ASK WHO WAS SPOKEN TO, never who should speak next: the reframe names somebody whenever anybody
   is mentioned — "Judy" to a line quoting Judy, "Panam" to `tell Panam I said hello`. All are aimed
   at V, and the last paragraph below refuses those three cases by name.
   THE V CLAUSE IS NOT FILLER: without it the model answers "V" on a turn that came back to the
   player — correct and useless, since the answer has to be a name we can match, or `none`.
   The eval's parser is stricter than the shipped one, so read those scores as a floor. #}
{# ══ ROLE ══════════════════════════════════════════════════════════════════════════════════════ #}
You are reading a conversation in Night City.

{# ══ THE QUESTION ══ `none` IS A FIRST-CLASS ANSWER and the wording must keep it that way: a stray
   answer turns a head at the wrong person and starts an exchange nobody asked for, while a missed
   one is silent and recoverable. The eval scores the two apart for that reason. #}
Answer who the LAST line was spoken TO, out of the people listed. Answer `none` unless the speaker
says words directly AT one of them -- calling them over, greeting them, or telling or asking them
something. Talking to V about them, however warmly, is `none`. Describing them is `none`. Mentioning
them, quoting them, or sending them a message through V is `none`.

V is the player and is never your answer: a line spoken to V is `none`.

{# ══ CONTRACT ══ AddresseeResolver::MatchNearby checks the answer against the roster that was sent,
   so a name off the list is DROPPED, never guessed at. One line out — anything longer is parsed
   from its last line, but do not rely on that. #}
Reply with exactly one line: the person's name or description, copied from the list, or the single
word none.
