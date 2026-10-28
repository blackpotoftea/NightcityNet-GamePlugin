{# news.job.tpl — a `job` story (news/JobStory.cpp): a gig's public outcome, the user half beside news.system.tpl.
   Variables: `story` = {kind, facts: {angle, dogtown, leak, hoursAgo, district?, breaking?}}. The angle is authored in
   tools/gig_news.py and is everything a reporter knows; nobody who did it is ever in it. #}
## The story

{% if existsIn(story.facts, "breaking") %}This is breaking news, cutting into the programme: open the bulletin by saying so.
{% endif %}
{% if story.facts.dogtown %}This is reported out of Dogtown, the walled-off district.
{% else if existsIn(story.facts, "district") %}Where: {{ story.facts.district }}.
{% endif %}
{% if story.facts.leak %}This came to light through material handed to the press: report it as a revelation, from documents and sources, not as an event the station saw.
{% else if story.facts.hoursAgo < 2 %}It happened within the last hour or two.
{% else %}It happened about {{ story.facts.hoursAgo }} hours ago.
{% endif %}
What is known: {{ story.facts.angle }}
{% if story.facts.leak %}Say only what the material shows: do not invent a source, a quote, a sum or a reaction.
{% else %}Nobody has been named as responsible and there is no description of anyone involved: do not invent a suspect, a witness or a motive.
{% endif %}
