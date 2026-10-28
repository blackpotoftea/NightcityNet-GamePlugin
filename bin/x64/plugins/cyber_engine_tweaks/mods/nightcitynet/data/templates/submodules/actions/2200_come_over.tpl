{% if existsIn(profile, "available_actions") %}
{% if "Come Over" in profile.available_actions %}
- [ACTION: Come Over] — you set off to where {{ playerName }} is, in person, now. Use it when you have decided to
  go and see {{ playerName }} — you said you would come, {{ playerName }} asked you to, or what you have to do can only be done
  face to face. You are NOT there yet: say you are on your way, not that you have arrived. If you
  mean to come later, say so and use [ACTION: None].
{% endif %}
{% endif %}
