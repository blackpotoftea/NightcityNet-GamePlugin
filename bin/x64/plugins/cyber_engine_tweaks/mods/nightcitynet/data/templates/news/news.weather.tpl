{# news.weather.tpl — a `weather` story (news/WeatherStory.cpp), the user half beside news.system.tpl.
   Variables: `story` = {kind, facts: {weather, already, inHours, hours, breaking?}}, from our weather's forecast. #}
## The story

{% if existsIn(story.facts, "breaking") %}This is breaking news, cutting into the programme: open the bulletin by saying so.
{% endif %}
Severe weather: {{ story.facts.weather }}.
{% if story.facts.already %}It is over Night City now, expected to last about {{ story.facts.hours }} more hours.
{% else if story.facts.inHours <= 1 %}It reaches Night City within the hour, expected to last about {{ story.facts.hours }} hours.
{% else %}It is forecast to reach Night City in about {{ story.facts.inHours }} hours, expected to last about {{ story.facts.hours }} hours.
{% endif %}
This is a weather warning: tell people what is coming and what to do about it. No crime, no suspect.
