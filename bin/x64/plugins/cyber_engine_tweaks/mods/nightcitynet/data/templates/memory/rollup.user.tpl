{# rollup.user.tpl — the payload for the rolling summary.

   VARIABLES
     prev_summary  the summary as it stands (empty on the very first rollup)
     transcript    the lines that have just scrolled out of the window, oldest first

   PROGRESSIVE: the previous summary goes back in with the new lines and the model rewrites the whole
   thing, so it re-compresses every round instead of growing a paragraph per rollup.

   The "(nothing yet)" branch matters: an empty heading reads as a summary the model failed to
   produce, and it will try to explain the gap.

   The transcript names every speaker plainly ("V:", "Panam Palmer:") and marks NONE of them as
   "you" — see rollup.system.tpl. A line may carry a channel note after the colon ("V: (texted) …"),
   never inside the byline (docs/design/conversation-channel.md). #}
SUMMARY SO FAR:
{% if prev_summary != "" %}{{ prev_summary }}{% else %}(nothing yet — this is the beginning of the conversation){% endif %}

NEW TURNS:
{{ transcript }}
