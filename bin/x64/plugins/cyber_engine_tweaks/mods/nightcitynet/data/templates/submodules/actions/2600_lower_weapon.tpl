{% if existsIn(profile, "available_actions") %}
{% if "Lower Weapon" in profile.available_actions %}
- [ACTION: Lower Weapon] — you put your gun away and back down, right now. {{ playerName }} did what you asked, {{ playerName }} talked you round, or it is not worth it.

{% endif %}
{% endif %}
