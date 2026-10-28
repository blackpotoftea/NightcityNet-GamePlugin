{# rank.user.tpl — the chunk being rated.

   VARIABLE
     transcript   the same lines that were just sent to the summariser, oldest first

   Deliberately the SAME chunk, and deliberately WITHOUT the running summary. The summariser needs
   the history to compress against; the ranker must not have it, or it would rate the whole
   relationship rather than this moment in it -- and everything would come back "significant". #}
{{ transcript }}
