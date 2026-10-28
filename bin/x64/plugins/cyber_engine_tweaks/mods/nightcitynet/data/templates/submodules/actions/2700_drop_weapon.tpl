{% if existsIn(profile, "available_actions") %}
{% if "Drop Weapon" in profile.available_actions %}
- [ACTION: Drop Weapon] — you let go of your gun and it hits the ground, right now: you give up. You are outgunned, cornered, or told to drop it by somebody you believe will shoot. It is gone from your hand until somebody picks it up, so it is not the same as putting it away.

{% endif %}
{% endif %}
