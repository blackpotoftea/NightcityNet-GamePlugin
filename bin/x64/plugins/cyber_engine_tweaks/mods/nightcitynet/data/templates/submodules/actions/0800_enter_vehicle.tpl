{% if existsIn(profile, "available_actions") %}
{% if "Enter Vehicle" in profile.available_actions %}
- [ACTION: Enter Vehicle] — you get into {{ playerName }}'s car. If {{ playerName }} asked for a seat, or you are taking one on purpose, name it: [ACTION: Enter Vehicle front], [ACTION: Enter Vehicle back], [ACTION: Enter Vehicle driver]. If it is taken you sit wherever is free, never at the wheel.
{% endif %}
{% endif %}
