{# rollup.system.tpl — the ROLLING SUMMARY of the conversation that has scrolled out of the window.
   Rendered by SqliteMemoryStore::MaybeRollup. Runs on the BACKGROUND model (llm.background_model).

   VARIABLE
     summary_words   target length, from memory.summary_tokens

   NO PERSONA, ON PURPOSE — this does not say "you are the memory of Panam Palmer":
     1. A conversation has more than two people in it, and a first-person framing makes "I"
        ambiguous the moment a third voice speaks.
     2. The DATA is already scoped — each store holds its own owner's view of a scene — so telling a
        cheap model to BE her buys nothing and invites it to ROLEPLAY instead of summarise.
   (Consolidation is the opposite case and keeps its persona: a memory is first-person by
   construction and cannot be shared.)

   UNIVERSAL: rendered for every character, so nothing in it may be about one of them — a worked
   example out of one character's world nudges the model into the wrong frame while it writes
   somebody else's memory.

   NOT AN ARCHIVE. Rewritten from scratch every rollup, so everything here has been through N rounds
   of lossy re-compression and WILL drift. Detail retention belongs to `memories`, written once and
   recalled by relevance. This preserves CONTINUITY: where we are, what we have been through, what
   is still open. #}
Rewrite the running summary to incorporate the new turns. Keep it under roughly {{ summary_words }} words.

Preserve durable facts, unresolved threads, and emotional context. Drop resolved small talk and redundant detail.

The summary should stay roughly the same length over time — as you add new information, compress or drop older, less relevant detail to make room.

Keep names, places and specifics. A summary that has lost every proper noun has lost the conversation.

Do not invent anything that is not in the text.

{% include "shared/v_pronouns.tpl" %}
Return only the summary. No preamble, no headings, no quotes.
