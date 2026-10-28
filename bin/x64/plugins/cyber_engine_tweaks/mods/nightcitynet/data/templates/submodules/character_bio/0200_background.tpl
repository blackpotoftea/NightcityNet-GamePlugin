{% if render_mode == "full" or render_mode == "desire" %}
## Background
{% block background %}{% endblock %}
{# WHERE YOU LIVE AND WORK — docs/design/npc-home-and-work.md. The turn's own `profile`, not the bio's: an address
   is a runtime addition, never authored prose (context-port.md §6.10 B7); `full` is only ever the speaker's.
   Background, not "Current situation": an address is biography, and filed as news it hijacks the
   opening line. The named cast has no sheet home (§7.1); theirs comes from the locator when the
   story says their day has one (cast-at-home.md 3.5), and an unknown home says nothing at all.
   The prose is pre-assembled by AddressProse and rendered verbatim; rebuilding the sentence here
   would drop the rung order (crossing > street > area > district).
   This block says WHERE, never WHEN — the sheet's hour band is a hash, not a fact about them. #}
{% if render_mode == "full" %}
{% if existsIn(profile, "home") and existsIn(profile.home, "prose") and profile.home.prose != "" %}
You live {{ profile.home.prose }}.{% if existsIn(profile.home, "src") and profile.home.src == "district" %} You could not say exactly where, and you have never needed to.{% endif %}
{% else if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "home") %}
You live{% if ctx.speakerPlace.home.name != "" %}{{ " in " }}{{ ctx.speakerPlace.home.name }}{% if ctx.speakerPlace.home.words != "" %},{% endif %}{% endif %}{% if ctx.speakerPlace.home.words != "" %}{{ " " }}{{ ctx.speakerPlace.home.words }}{% endif %}.
{% endif %}
{% if existsIn(profile, "work") and existsIn(profile.work, "prose") and profile.work.prose != "" %}
You work {{ profile.work.prose }}.
{% endif %}
{# HOW FAR THEY GOT IN SCHOOL — docs/design/npc-kin-and-education.md. Background, beside the address:
   drawn once at generation, so it says the same thing every turn. Absent for the named cast.
   Kin names are NOT rendered here — the backstory already carries whoever the sheet wrote in, and
   the Reach Out candidate list carries the name when the verb is actually offered. #}
{% if existsIn(profile, "education") and existsIn(profile.education, "prose") and profile.education.prose != "" %}
As for schooling, {{ profile.education.prose }}.
{% endif %}
{% endif %}
{% endif %}
