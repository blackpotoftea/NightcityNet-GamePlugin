{% if existsIn(profile, "available_actions") %}
{% if "Change Seat" in profile.available_actions %}
- [ACTION: Change Seat <seat>] — you move to another seat in the car you are in: front, back, back left, back right, or driver. You climb out and walk round to it. Only when {{ playerName }} asks or you have a reason; a seat somebody is in stays theirs, and you stay put.
{% endif %}
{% endif %}
