{% if existsIn(profile, "available_actions") %}
{# THE ONE PHONE VERB (docs/design/one-reach-verb.md). YOU are always the one calling or texting; the
   name is who you reach. `Call` and `Send Message` were retired into it: `Call Mama Welles` rang V
   as the speaker (2026-10-10). A call HAPPENS within a second and is never a promise to ring later. #}
{% if "Reach Out" in profile.available_actions %}
- [ACTION: Reach Out <name>] — you phone or text somebody right now, and the name says who: {{ playerName }}, or
  somebody who is NOT here — a friend, a colleague, a relative, somebody you just mentioned. Reach {{ playerName }}
  when {{ playerName }} asked you to call or text, wants to check your number works, or needs something to keep —
  an address, a name, a number. Reach anybody else when {{ playerName }} asks you to get hold of them, or when you
  decide to; what they say comes back to you. If you mean to do it later, say so and use [ACTION: None].
{% endif %}
{% endif %}
