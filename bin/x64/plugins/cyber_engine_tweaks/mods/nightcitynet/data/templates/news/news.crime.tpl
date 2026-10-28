{# news.crime.tpl — a `crime` story (news/CrimeStory.cpp), the user half beside news.system.tpl.
   Variables: `story` = {kind, facts}. Every field guarded: a place that would not read is absent, never "None". #}
## The story

{% if existsIn(story.facts, "breaking") %}This is breaking news, cutting into the programme: open the bulletin by saying so.
{% endif %}
{% if story.facts.heardOnly %}Shots were reported{% else %}A crime was reported{% endif %}{% if existsIn(story.facts.place, "name") and story.facts.place.name != "" %}{{ " at " }}{{ story.facts.place.name }}{% endif %}{% if existsIn(story.facts.place, "district") and story.facts.place.district != "" %}{{ ", " }}{{ story.facts.place.district }}{% endif %}.
{% if length(story.facts.crimes) > 0 %}What the caller reported: {{ join(story.facts.crimes, ", ") }}{% if story.facts.crimeCount > length(story.facts.crimes) %}{{ " (" }}{{ story.facts.crimeCount }}{{ " offences in all)" }}{% endif %}.
{% endif %}
{% if story.facts.deaths > 0 %}Dead: {{ story.facts.deaths }}.
{% endif %}
{% if existsIn(story.facts, "suspectName") %}The suspect was identified as {{ story.facts.suspectName }}, a merc.
{% endif %}
{% if existsIn(story.facts, "suspect") %}Witnesses described the suspect as {{ story.facts.suspect }}.
{% else %}No witness saw the suspect.
{% endif %}
{% if story.facts.accomplices > 0 %}The suspect was not alone: {{ story.facts.accomplices }} more with them.
{% endif %}
{% if existsIn(story.facts, "vehicle") %}Vehicle: {{ story.facts.vehicle }}.
{% endif %}
