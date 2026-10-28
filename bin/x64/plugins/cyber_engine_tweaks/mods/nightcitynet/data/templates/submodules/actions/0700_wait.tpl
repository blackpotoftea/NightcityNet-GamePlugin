{% if existsIn(profile, "available_actions") %}
{% if "Wait" in profile.available_actions %}
- [ACTION: Wait] — you stay where you are while {{ playerName }} goes off. If you said how long you would wait, put it in the tag: [ACTION: Wait 1 hour], [ACTION: Wait 20 minutes], or [ACTION: Wait until you're back] if you would wait however long it takes. Without one you give up after a while and go about your day.
{% endif %}
{% endif %}
