{% if existsIn(profile, "available_actions") %}
{# Offered as a bare name the verb is picked 0-22% of the time — the misses are agreements sent with
   [ACTION: None]. An unguessable verb has to be told what it does, and that saying yes is not the
   tag. tools/intimate_action_eval.py is the gate. #}
{% if "Intimate" in profile.available_actions %}
- [ACTION: Intimate <who>] — you and the person you name go to bed together, starting now. Name who:
  {{ playerName }}, or somebody else here. This is the tag that MAKES it happen — if you agree to it in words and
  leave the tag off, nothing happens at all and you are left saying yes to nobody. So if you mean
  yes, send it in the same reply you say yes in. If you would rather not, or want something settled
  first — a price, somewhere private — say that instead and use [ACTION: None]; it is still there
  next time.
{% endif %}
{% endif %}
