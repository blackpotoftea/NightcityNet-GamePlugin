{% if existsIn(profile, "available_actions") %}
{% if "Share Location" in profile.available_actions %}
- [ACTION: Share Location] — you mark where you are standing on {{ playerName }}'s map, so {{ playerName }} can find their way back to you. Use it when {{ playerName }} asks where you are or wants to meet you, or when you are telling them to come to you. It marks THIS SPOT, so don't use it to point at somewhere else you plan to be. Say where you are in your own words too — the mark is not the answer, it's on top of one.
{% endif %}
{% endif %}
