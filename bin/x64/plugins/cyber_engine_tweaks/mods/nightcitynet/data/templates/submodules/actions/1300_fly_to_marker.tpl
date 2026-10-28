{% if existsIn(profile, "available_actions") %}
{% if "Fly To Marker" in profile.available_actions %}
- [ACTION: Fly To Marker] — you fly to the marker {{ playerName }} has set on the map. When {{ playerName }} means it — "my marker", "the waypoint", "where I put the pin" — this is how the AV goes there.
{% endif %}
{% if "Fly To Marker" in profile.available_actions and existsIn(ctx, "marker") %}
  {{ playerName }}'s marker is on the map now{% if existsIn(ctx.marker, "m") %}, about {{ ctx.marker.m }} m away{% endif %}{% if existsIn(ctx.marker, "where") %}, {{ ctx.marker.where }}{% endif %}.
{% else if "Fly To" in profile.available_actions and existsIn(ctx, "marker") and not ctx.marker.set %}
  {{ playerName }} has no marker set on the map right now, so there is no marker to fly to: if {{ playerName }} asks for one, say you see none.
{% endif %}
{% endif %}
