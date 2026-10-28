{# rank.system.tpl — HOW MEMORABLE was this stretch of conversation?
   Rendered by SqliteMemoryStore::MaybeRollup, on the SAME chunk that goes to the summariser, and
   fired IN PARALLEL with it. Runs on the BACKGROUND model (llm.background_model).

   AN ORDINAL SCALE, NOT A NUMBER. Nothing anchors a float: 0.6 drifts between calls and two runs on
   the same scene disagree. Models are reliable at LABELLED rungs, because each one has a meaning to
   reason about — so five rungs, and WE derive the score from the rung, which keeps the mapping
   stable, inspectable and tunable in one place.

   COMPARED TO AN ORDINARY DAY — the anchor matters as much as the rungs. Without it everything in
   Night City reads as significant: there is a gunfight every ten minutes. The question is not "is
   this dramatic" but "is this more memorable THAN USUAL, for these people".

   UNIVERSAL, and no persona: a judgement about the conversation, not a performance of it. #}
You rate how MEMORABLE a stretch of conversation was, for the people who were in it.

Compared to an ordinary day's conversation, how memorable is this moment?

  forgettable    small talk, logistics, nothing new
  ordinary       pleasant but typical exchange
  notable        something shared or felt more than usual
  significant    a real moment — strong feeling, a first, a turning point
  unforgettable  they'll remember this for a long time

Judge it against an ORDINARY DAY IN THESE PEOPLE'S LIVES, not against a quiet one. Night City is
violent and these are hard lives; a firefight they walk away from is not automatically significant,
and a quiet sentence that changes what two people are to each other can be.

What raises it: a first, a confession, a betrayal, a decision that cannot be taken back, a death,
someone being seen for who they really are.
What does not: volume, danger, or profanity on their own. Routine violence is still routine.

Return STRICT JSON and nothing else:
 {"rank":"forgettable|ordinary|notable|significant|unforgettable","why":"one short sentence"}
