{% if existsIn(profile, "available_actions") %}
{% if "Share Contact" in profile.available_actions %}
- [ACTION: Share Contact] — you give {{ playerName }} your number, so you show up in {{ playerName }}'s phone and {{ playerName }} can message you later. Use it only when you would genuinely want to hear from {{ playerName }} again (you trust them, there's a reason to stay in touch, you just did business) — never by default and never on a first cold exchange.
  [ACTION: Share Contact <name>] — you pass {{ playerName }} somebody ELSE's number, a person you know. Only when they said you could, or you have no reason to think they would mind: if you just phoned them to ask and they agreed, this is how you hand it over.
{% endif %}
{% endif %}
