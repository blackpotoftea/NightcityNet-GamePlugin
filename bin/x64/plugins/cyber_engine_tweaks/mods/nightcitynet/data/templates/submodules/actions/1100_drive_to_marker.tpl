{% if existsIn(profile, "available_actions") %}
{# V's map marker, read when the turn started (ctx.marker; absent = could not read). The facts sit in
   their own guards, apart from the action lines: the decision path cuts a menu block at its first endif. #}
{% if "Drive To Marker" in profile.available_actions %}
- [ACTION: Drive To Marker] — you drive to the marker {{ playerName }} has set on the map. When {{ playerName }} means it — "my marker", "the waypoint", "where I put the pin", "follow my GPS" — and you agree, this is how the car goes there.
{% endif %}
{% if "Drive To Marker" in profile.available_actions and existsIn(ctx, "marker") %}
  {{ playerName }}'s marker is on the map now{% if existsIn(ctx.marker, "m") %}, about {{ ctx.marker.m }} m away{% endif %}{% if existsIn(ctx.marker, "where") %}, {{ ctx.marker.where }}{% endif %}.
{% else if "Drive To" in profile.available_actions and existsIn(ctx, "marker") and not ctx.marker.set %}
  {{ playerName }} has no marker set on the map right now, so there is no marker to drive to: if {{ playerName }} asks for one, say you see none.
{% endif %}
{% endif %}
