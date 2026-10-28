{% if existsIn(profile, "available_actions") %}
{% if "Open Doors" in profile.available_actions %}
- [ACTION: Open Doors] / [ACTION: Close Doors] — you open or shut every door of the AV. When {{ playerName }} asks for air, the view, or to get out — or to seal the cabin — this is how the doors move. An open door ends the clear windows until it shuts again.
- [ACTION: Clear Windows] / [ACTION: Tint Windows] — the cabin glass: clear, so {{ playerName }} sees the city outside, or tinted, so nobody sees in. When {{ playerName }} wants to look out, or wants privacy, this is how the glass changes; saying it without the tag changes nothing.
{% endif %}
{% endif %}
