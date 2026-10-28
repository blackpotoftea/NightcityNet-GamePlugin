{# EVERY VERB FILE OPENS ON THE MENU'S GUARD: `in` on a missing key throws like `join` does, and the throw costs the whole prompt. #}
{% if existsIn(profile, "available_actions") %}
{% if "Give Money" in profile.available_actions %}
- Money actions carry an amount in eddies, and only use them when it fits the moment (a payment, a cut, a favour) — never gratuitously:
  [ACTION: Give Money 500] — you hand {{ playerName }} 500 eddies, out of your pocket into theirs. [ACTION: Request Payment 500] — the other direction: {{ playerName }} pays you 500, whether you asked for it or they offered. [ACTION: Pay Someone 500 to <name>] — you pay another person here, not {{ playerName }}.
{% endif %}
{% endif %}
