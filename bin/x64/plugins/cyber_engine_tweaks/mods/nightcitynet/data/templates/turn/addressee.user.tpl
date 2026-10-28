{# addressee.user.tpl — the room and the conversation. The only part that changes between calls.
   Rendered by AddresseeResolver alongside addressee.system.tpl.
   Variable: `p` = { nearby: [ctx.nearby rows], lines: [{who, text}] }.

   THE ROSTER IS RENDERED THE WAY context.tpl RENDERS IT, character for character — that is why this
   file is not shorter. The model copies a name back for us to match, so a roster spelled differently
   here is a different list of people. tools/next_speaker_eval.py asserts the two still agree.
   The role is a SENTENCE AFTER the list, never inside an entry: folded in, addressing drops from
   100% to 0% (tools/to_tag_replay.py). An entry the model may copy has to stay byte-identical.

   PREFILL IS THE COST OF THIS CALL: ~731 ms against 290 ms for a trivial prompt, so the roster and
   transcript are ~440 ms of it. To make it faster, shorten THIS file — and measure the short form
   as its own eval arm first. #}
{% if existsIn(p, "nearby") and length(p.nearby) > 0 %}
Nearby: {% for n in p.nearby %}{% if existsIn(n, "known") and not n.known %}{{ n.label }} ({{ n.distanceM }}m{% if (existsIn(n, "hostile") and n.hostile) or (existsIn(n, "attitude") and n.attitude == "Hostile") %}, hostile{% endif %}){% else %}{{ n.name }} ({{ n.distanceM }}m{% if existsIn(n, "hostile") and n.hostile %}, Hostile{% else if existsIn(n, "attitude") and n.attitude != "unknown" %}, {{ n.attitude }}{% endif %}){% endif %}{% if not loop.is_last %}, {% endif %}{% endfor %}.
{% for n in p.nearby %}{% if existsIn(n, "known") and not n.known and existsIn(n, "roleWord") and n.roleWord != "" %}{{ n.label }} is {{ n.roleWord }}. {% endif %}{% endfor %}
{% else %}
{# NOBODY TO NAME. GateOpen refuses this case before the call is made, so reaching it means the
   packet and the gate disagree -- render a list with nothing in it rather than a sentence claiming
   the street is empty, and let the answer be `none`. #}
Nearby: nobody.
{% endif %}

The conversation so far:
{% for l in p.lines %}
{{ l.who }}: "{{ l.text }}"
{% endfor %}
