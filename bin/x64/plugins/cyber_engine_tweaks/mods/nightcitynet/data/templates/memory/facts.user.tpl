{# facts.user.tpl — the chunk to extract facts from.

   VARIABLE
     transcript   the same lines that went to the summariser and the ranker, oldest first

   The SAME chunk as the other two calls and, like the ranker, deliberately WITHOUT the running
   summary: with it, this re-extracts facts from prose it wrote itself, and "implied" starts meaning
   "inferred from my own inference". #}
Conversation excerpt:
<<<
{{ transcript }}
>>>
