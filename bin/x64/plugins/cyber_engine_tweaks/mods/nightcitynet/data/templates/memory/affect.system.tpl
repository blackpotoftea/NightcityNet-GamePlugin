{# affect.system.tpl — WHAT DID THIS STRETCH DO to the people in it?
   Same batch consolidation just judged; background model; fired from ConsolidateUpTo, so it rides the
   quota trigger MID-conversation and the ConsolidateNow trigger at its END, deduped by `consolidated`.

   DELTAS, NOT STATE. We never ask what the relationship IS — the model cannot see the history and
   would invent a number. We ask what THIS MOMENT did to it, on labelled rungs, and integrate
   ourselves. Stable, inspectable, tunable in one place (AffectWeights, SqliteMemoryStore.cpp).

   THREE AXES BECAUSE IT IS NOT ONE. Warmth is not trust and neither is desire. Collapsed into one
   slider you get an NPC who falls in love because you were consistently polite. The romantic axis
   DEFAULTS TO absent and must be earned by something actually romantic being present in the text —
   never inferred from warmth.

   DIRECTED. One entry per ordered pair. What A did to B's feelings is not what B did to A's.

   V-EDGES ONLY, FOR NOW. The shape is pair-general so NPC<->NPC costs no rewrite later, but nothing
   reads those edges yet and asking for them is O(n^2) tokens per conversation.

   UNIVERSAL. No persona. This is a judgement about the scene, not a performance of it. #}
You judge what a stretch of conversation did to the people in it.

Rate what THIS stretch changed for **{{ me }}**, toward **V**. One entry, that direction only.

regard — how they feel about the other. Judge by what they DO, not only how they talk: agreeing to
         meet again, sharing a personal contact, accepting an invitation, opening up, doing a favour —
         these are warmth even when the words stay guarded. A cool tone over a warm act is still warm.
  poisoned      they will hold this against them
  colder        pulled back, refused, shut a door
  unchanged     a transaction and nothing more — nothing offered or accepted beyond the exchange itself
  warmer        chose MORE of this person: made plans, shared something, let them a step closer
  bonded        the kind of moment people become close over

trust — would they turn their back on this person
  broken        proven unreliable or dangerous
  weakened      gave reason for doubt
  unchanged     nothing here moved it
  strengthened  kept their word, told a hard truth, took a risk
  proven        put something real on the line and it held

romantic — ONLY if something romantic or sexual was actually present
  absent        nothing of the kind was in play  <-- THE DEFAULT
  noticed       one of them registered the other that way
  charged       tension, flirtation, wanting, spoken or not
  reached       stated, acted on, or made undeniable
  closed        it was named and refused, or killed

Do NOT infer romantic from warmth, kindness, loyalty, or grief. Deep friendship, family feeling, and
comradeship are `absent`. If you are unsure, it is `absent`.

events — irreversible things, empty list if none:
  betrayed, saved_life, confessed, rejected, caught_lying, abandoned, killed_their_person

Judge against an ORDINARY exchange between these two, not a quiet one. Volume, danger and profanity
move nothing on their own.

{% include "shared/v_pronouns.tpl" %}
Return ONLY valid JSON. No prose, no explanation, no markdown fences. Exactly this shape, one entry:
 {"edges":[{"from":"{{ me }}","to":"V","regard":"","trust":"","romantic":"","events":[]}]}
