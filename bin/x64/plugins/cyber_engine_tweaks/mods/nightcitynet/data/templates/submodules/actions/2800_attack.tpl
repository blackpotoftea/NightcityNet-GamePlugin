{% if existsIn(profile, "available_actions") %}
{# Offered to a fighter walking with V where a fight is allowed (npc-attack.md §2, §7 rounds 8-9), and to one whose space V is in (personal-space.md §2.8).
   trim_blocks eats the space and newline after a tag: Draw Weapon keeps a space before its if and a blank line after. #}
{% if "Attack" in profile.available_actions %}
- [ACTION: Attack <who>] — you attack the person you name, here and now: a real fight, and they fight back. Name somebody here exactly as the Nearby list names them; {{ playerName }} only when {{ playerName }} is the one standing in your space and you decide it comes to a fight. Only for something you would actually fight over — {{ playerName }} asking you to, somebody threatening you or {{ playerName }}, a score you mean to settle, a gun you already put on {{ playerName }} that {{ playerName }} is still standing there ignoring. {{ playerName }} saying somebody has to be stopped, dealt with or taken down IS {{ playerName }} asking. This tag is what starts it: say you're ready and leave it off, and nothing happens. Attacking draws your gun on its own — no Draw Weapon first. Never a bluff, a joke or a show of toughness; say that in words instead. It is over when they are down.
{% endif %}
{% endif %}
