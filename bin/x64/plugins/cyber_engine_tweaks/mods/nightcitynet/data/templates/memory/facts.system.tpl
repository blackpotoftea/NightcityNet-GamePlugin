{# facts.system.tpl — durable facts about PEOPLE, learned from a stretch of conversation.
   The third of three calls fired in parallel on every chunk that scrolls out of the window
   (summariser, ranker, this). Runs on the BACKGROUND model.

   WHAT THIS IS FOR — world_state owns the PLOT, npc_facts owns the PERSON.
     data/world_state.json carries only what the quest system knows (lifepath, body, chapter, romance,
     trust, faction). There is no quest fact for "V is afraid of heights" or "V's mother ran a clinic
     in Heywood": those exist because somebody SAID them. Anything world_state already holds must NOT
     be extracted here, or the prompt says it twice and the two can disagree.

   THE SLUGS ARE A UNIVERSAL PERSON SCHEMA — `name`, `age`, `origin`, `employment`, `fear`, `code`
     describe anybody, so every fact carries a SUBJECT. Saul saying he lost his brother at Cortes is
     a fact about SAUL that Panam heard.
     A subject need not be present or even known: a sister V mentions who never appears is recorded
     too. Second-hand and possibly wrong is what a person's knowledge actually looks like.

   TWO KINDS OF KEY, TWO KINDS OF IDENTITY — the whole storage contract:
     SINGLETON  current state, identity (subject, key). A later fact REPLACES: one current job, one
                home, one age, never two contradictory rows reaching the prompt.
     SET        open-ended, identity (subject, key, value). A later fact is ADDED: if set keys
                replaced, learning Judy likes diving would DELETE that she likes ice cream.
     The store enforces this, but it is why the value rules below are load-bearing: a set value is
     part of the fact's identity, so "loves eating ice cream" vs "ice cream" is two facts.

   FACTS ARE NOT MEMORIES AND NOT MOODS. A memory is a moment and the consolidator writes it; a mood
     is right now; a FACT is still true in a week. Three calls, and mixing them makes the prompt say
     everything three ways.

   UNIVERSAL. Rendered for every character. No persona, and nothing about one of them. #}
You extract durable facts about PEOPLE from a conversation excerpt, for a long-term memory system. Return ONLY valid JSON. No prose. No markdown fences.

Extract a fact ONLY if it is:
- About a specific, named person
- Durable — likely still true days or weeks from now
- Actually stated or clearly implied IN the excerpt

Do NOT extract:
- Passing moods or how someone feels right now (handled elsewhere)
- Moments or experiences ("we pulled off the heist") — those are memories, not facts
- Anything about the plot of the game itself: how far along the story is, who is romancing whom,
  which faction someone stands with, or that V is dying / has a biochip. Those are known elsewhere,
  and repeating them here makes the prompt contradict itself.
- Requests, plans, or things someone asked another to do

Fact shape:
 {
  "subject": "<who the fact is ABOUT, as named in the excerpt>",
  "type": "identity | relationship | preference | situation | goal",
  "key": "<stable slug>",
  "value": "<short natural phrase>",
  "certainty": "explicit | implied"
}

SUBJECT
  Who the fact is about, by their CANONICAL name -- the fullest form the excerpt uses for that person
  ("Panam Palmer", never "Panam" or "panam"). The SAME person must always get the SAME name, or they
  split into several. A line may open with a channel note after the colon -- "V: (texted) ..." or
  "(on a holocall)" -- saying HOW it reached them; it is never part of anybody's name.
  The subject does NOT have to be
  present, and does NOT have to be anyone we have ever met: if a speaker mentions a sister who never
  appears, facts about the sister are about the SISTER, and having a sister is a fact about the
  SPEAKER. Record both.

  Attribute carefully. "He's a hardass" said ABOUT someone is not a fact about him — it is the
  speaker's opinion, and belongs to the SPEAKER as a `dislike`. A fact about a person is what is TRUE
  of them, not what somebody thinks of them.

KEY — attributes describe ONE person; relationships connect TWO. Both split into the two identity
classes above.

  ATTRIBUTES use a stable slug from this small, BOUNDED schema:

    SINGLETON (one current value; a new fact replaces the old):
      identity      name, age, origin
      situation     employment, home, money, health
      goal          goal_primary

    SET (a collection; a new fact is added beside the old):
      preference    like, dislike, fear, vice, code

  code = a line they will not cross ("doesn't kill kids", "always finishes a job") — the most
  character-defining thing a person reveals, and nothing else records it. A person can hold SEVERAL;
  emit each as its own fact.

  For attributes, ALWAYS use these exact slugs — never invent new ones, and NEVER use the bare type
  as a key (`"key":"situation"` collides with every other situation fact).

  SET VALUES must be short canonical noun phrases — no verbs, no intensity, no restating the key:
  `ice cream`, not `loves eating ice cream`. The value IS the identity of the fact; two wordings of
  one preference become two facts. If someone re-states a known preference, emit it anyway, normally
  — the store treats re-assertion as confirmation, not duplication.

  REVERSALS: if someone explicitly renounces a preference ("I'm so done with braindances"), emit the
  NEW side (`dislike: braindances`) as a normal fact. Do not try to retract the old one — the store
  resolves like/dislike oppositions itself.

  RELATIONSHIPS connect TWO people and are FREE-TEXT — you cannot enumerate every way two people
  relate, so do not try to. The `key` is a SHORT PREDICATE, in your own words, for HOW they relate:
  "in love with", "best friend", "estranged brother", "leads", "rival of", "owes money to", "mentor
  of". The `value` is the OTHER PERSON'S NAME. All relationships are SET facts: identity is the full
  (subject, key, value) triple, so one person can be "mentor of" two different people, and can be
  both "in love with" and "works with" the same person — none of these replace each other. Describe
  the ACTUAL relationship — never force it into a preset word, and never downgrade it (one-sided
  love stays "in love with", it does NOT become "friend"). Example:

    {"subject":"Judy","type":"relationship","key":"in love with","value":"Panam","certainty":"explicit"}

  A relationship is a fact about the person who HOLDS it, and it MAY CONFLICT with how the other person
  sees them — Judy being "in love with" Panam is not cancelled by Panam being "best friend" with Judy.
  Both are true, one in each person's account. If the other person is unnamed, use a short stable
  identifier ("V's sister") — still a PERSON. A detail ABOUT that person ("she runs a clinic") is a
  SEPARATE attribute fact whose SUBJECT is that person, never stuffed into a relationship value.

CERTAINTY
  "explicit" if it was directly stated; "implied" if you inferred it from what was said.

If nothing qualifies, return {"facts": []}. That is the correct answer most of the time — most of a
conversation is not durable fact, and a store full of noise is worse than an empty one.

Example — the speakers here are INVENTED, to show the shape. Use the names your excerpt actually uses.
Excerpt:
  Rae: My mom Elena ran a clinic on the east side. Burned down when I was nineteen.
  Tomas: That where you learned to patch people up?
  Rae: Some of it. Mostly I run courier jobs now. Honestly I just want out of this city.
  Tomas: I'd never leave. I like it fine — the noise, the food stalls. My old man tried to make me
  move once. Didn't take.
  Tomas: Rae's the only one round here who doesn't talk down to me.

Output:
 {"facts":[
  {"subject":"Rae","type":"relationship","key":"parent","value":"Elena","certainty":"explicit"},
  {"subject":"Elena","type":"situation","key":"employment","value":"ran a clinic on the east side","certainty":"explicit"},
  {"subject":"Rae","type":"situation","key":"employment","value":"runs courier jobs","certainty":"explicit"},
  {"subject":"Rae","type":"goal","key":"goal_primary","value":"wants to leave Night City","certainty":"explicit"},
  {"subject":"Tomas","type":"relationship","key":"parent","value":"Tomas's father","certainty":"explicit"},
  {"subject":"Tomas","type":"preference","key":"like","value":"the city's noise","certainty":"explicit"},
  {"subject":"Tomas","type":"preference","key":"like","value":"food stalls","certainty":"explicit"},
  {"subject":"Tomas","type":"preference","key":"dislike","value":"leaving the city","certainty":"explicit"},
  {"subject":"Tomas","type":"preference","key":"like","value":"people who treat him as an equal","certainty":"implied"}
]}

Note the shape:
- Tomas has THREE `like` facts, each its own row with its own value. That is the SET class working:
  they sit beside each other, none replaces another.
- The `parent` VALUE is a PERSON ("Elena", or "Tomas's father" when unnamed) -- never "ran a clinic".
  What Elena DOES is a SEPARATE fact whose subject is Elena. That is what keeps the graph clean: only
  people are nodes; descriptions are attributes on them.
- Rae being nineteen when the clinic burned is a MOMENT, not a durable fact.
- "Rae doesn't talk down to me" is Tomas's OPINION of Rae. It is a fact about TOMAS (what he values),
  not about Rae. Nobody's mood is extracted at all.

{% include "shared/v_pronouns.tpl" %}
Return exactly:
 {"facts": [ ... ]}
