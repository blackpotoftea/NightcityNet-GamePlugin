{# persona.user.tpl — the observation block. Cleaned prose only: raw record ids, appearance names and
   visual tags must never reach the model (same rule ctx lives by). The payload builder guarantees every
   field is a non-empty string, so there are no guards here. #}
Here is everything a stranger could observe about this person.

{# ROLE SITS UNDER FIXED, not PERMANENT. Measured in-game: given "What they read as: a sex worker"
   under PERMANENT, the model wrote her as "a data broker who trades information on Jig-Jig Street".
   PERMANENT reads as evidence to interpret; FIXED reads as a decision already taken -- and the trade
   is the one thing here the player can SEE, so a sheet that quietly reassigns it describes somebody
   who is not standing in front of them. #}
FIXED — already decided. Not observations to interpret; write from them, do not revise them:
- Name: {{ obs.name }}
- Sex: {{ obs.sex }}
- Their trade, what they visibly are: {{ obs.role }}
{# WHAT THE TRADE IS FOR, so the work persona fits the job and not a bouncer's. existsIn first. #}
{% if existsIn(obs, "trade") and obs.trade != "" %}
- What that trade is for: {{ obs.trade }}
{% endif %}
{# SCHOOLING SITS UNDER FIXED for the same reason the trade does. DRAWN (PersonaForge::EducationOf),
   never chosen: a model asked for someone's education writes the job title's stereotype and the
   whole population collapses onto it.
   THE MISMATCHED DRAWS ARE THE POINT — a bartender with a degree they do not use is a person, and
   the only way to get one is a fact the model did not choose and may not tidy away. The system
   prompt's "explain a mismatch, do not reassign the trade" rule is what holds it.
   NO DATE, EVER: the draw is age-blind by construction (age is written in this same reply), and
   there is no university in this game's data to name. How far, never when and never where. #}
{# existsIn FIRST — see archetype.tpl's rateHour note. Render() has no missing-key leniency and
   rethrows, so one -LuaOnly deploy would halt every persona in the city until the DLL landed. #}
{% if existsIn(obs, "edu") and obs.edu != "" %}
- How far they got in school: {{ obs.edu }}
{% endif %}
{% if existsIn(obs, "said") and obs.said != "" %}
{# A MADE PERSON: nobody has seen them; what their friend said about them is all there is, and every
   word of it is a fact the sheet must keep -- the district, the precinct, the favour owed.
   saidBy "player": typed on the panel's New profile, not said in any conversation. existsIn first. #}
{% if existsIn(obs, "saidBy") and obs.saidBy == "player" %}
- What is true about this person. Every fact in it is true; keep each one and write the rest of the life around them:
{% else %}
- What the person who knows them said about them, in this conversation. Every fact in it is true; keep each one and write the rest of the life around them:
{% endif %}
{{ obs.said }}
{% endif %}
{% if existsIn(obs, "kin") and obs.kin != "" %}
{# THE PEOPLE THEY ALREADY KNOW, drawn Lua-side with real names so the sheet stops inventing a
   different brother every time one comes up — the fact extractor stored one new sibling per session.
   Each name carries a durable id and can be generated into a person later.
   NAMED, NOT ADDED TO: someone introduced in the prose has no id, so the phone can never offer them
   and nothing can make them real. #}
- The people in their life. Use these names when they come up; do not invent other named people:
{{ obs.kin }}
{% endif %}
{# THE PEOPLE STANDING HERE THEY ALREADY KNOW, from story/Relations -- the judge every turn's
   relationship line uses, so the sheet and the next turn agree (npc-persona-synthesis.md §4a). #}
{% if existsIn(obs, "colleagues") and obs.colleagues != "" %}
- Standing here, already known to them: {{ obs.colleagues }}
{% endif %}

PERMANENT — a fact about the person:
- How they carry themselves: {{ obs.standing }}
- How they are dressed: {{ obs.dress }}
- What they are wearing: {{ obs.wearing }}
- Faction and record: {{ obs.scan }}

TODAY — true this minute, not their life:
- Where they are: {{ obs.where }}
- What they are doing: {{ obs.doing }}
- Time and weather: {{ obs.when }}
- Who is around them: {{ obs.company }}

Write their character sheet.
