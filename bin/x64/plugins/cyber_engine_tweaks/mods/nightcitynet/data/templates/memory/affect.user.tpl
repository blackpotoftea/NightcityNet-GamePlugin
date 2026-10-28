{# affect.user.tpl — the stretch being judged.

   VARIABLES
     me           this NPC's display name, so the model knows which side of the pair they are
     transcript   the batch consolidation just judged, oldest first

   The SAME lines the memory pass read, deliberately WITHOUT the running summary: with it, this call
   reads prose the system wrote about itself and treats its own inference as evidence. Same rule for
   the ranker and the fact extractor.
   No current state either — this reports a DELTA, and knowing where the relationship stands tempts
   it to report a destination instead. #}
The people in this stretch: **{{ me }}** and **V**.

<<<
{{ transcript }}
>>>
