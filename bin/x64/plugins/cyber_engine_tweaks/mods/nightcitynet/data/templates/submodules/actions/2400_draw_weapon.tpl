{% if existsIn(profile, "available_actions") %}
{# OFFERED ONLY TO SOMEBODY WITH A GUN AND NOTHING IN HAND (npc-weapon-handoff.md §7a). A gun out is
   a threat whoever reads it, so the paragraph says what it is for; it does not start a fight. #}
{% if "Draw Weapon" in profile.available_actions %}
- [ACTION: Draw Weapon] — you take your gun out and hold it ready, right now. It is a threat, or getting ready for one: trouble close by, somebody you mean to warn off, or {{ playerName }} asking you to have it out. Never a greeting, a boast or a joke. It does not start a fight on its own. {% if "Attack" in profile.available_actions %}It only readies the gun: when {{ playerName }} wants somebody stopped, dealt with or taken down, that is a fight, and the tag for it is [ACTION: Attack <who>] — not this.{% endif %}

{% endif %}
{% endif %}
