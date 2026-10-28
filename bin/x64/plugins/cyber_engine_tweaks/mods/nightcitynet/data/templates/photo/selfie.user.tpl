{# selfie.user.tpl — THE ONE PHOTOGRAPH, and the only part that changes between calls.
   Rendered beside selfie.system.tpl. Variable: `p` = the packet the selfie composer built.

   EVERY OPTIONAL FIELD IS GUARDED: the packet comes from several Lua sources, any of which can
   decline to answer, and an unguarded field renders a blank line or "None" as if it were a fact.
   THE IDS ARE SHOWN because the contract asks for one back; the LABELS are what the model chooses
   on. Labels alone force prose we then have to fuzzy-match to an id. #}
## Who is sending it

{% if existsIn(p, "actor") %}
{% if existsIn(p.actor, "name") and p.actor.name != "" %}{{ p.actor.name }}{% else %}Someone{% endif %}{% if existsIn(p.actor, "gloss") and p.actor.gloss != "" %}{{ " — " }}{{ p.actor.gloss }}{% endif %}.
{% if existsIn(p.actor, "role") and p.actor.role != "" %}They are {{ p.actor.role }}.
{% endif %}
{% if existsIn(p.actor, "wearing") and p.actor.wearing != "" %}Right now they are wearing {{ p.actor.wearing }}.
{% endif %}
{% if existsIn(p.actor, "doing") and p.actor.doing != "" %}They are {{ p.actor.doing }}.
{% endif %}
{% else %}
A stranger — nothing was readable about them.
{% endif %}
{# THE RELATIONSHIP IS THE WHOLE REGISTER OF THE MESSAGE. The same picture sent to a lover, a
   contact and someone met once is three different messages, and this is the only line that says
   which. #}
{% if existsIn(p, "rel") and existsIn(p.rel, "familiarity") and p.rel.familiarity != "" %}
To V they are {{ p.rel.familiarity }}{% if existsIn(p.rel, "sentiment") and p.rel.sentiment != "" %}, {{ p.rel.sentiment }}{% endif %}{% if existsIn(p.rel, "lover") and p.rel.lover %}, and lovers{% endif %}.
{% endif %}
{% if existsIn(p, "mood") and p.mood != "" %}
They are feeling {{ p.mood }}.
{% endif %}

{# WHY THERE IS A PHOTOGRAPH AT ALL. Without this the composer is guessing at the moment, and a
   selfie with no occasion is the thing that reads as a bot. #}
## What just happened

{% if existsIn(p, "asked") and p.asked != "" %}
V said: "{{ p.asked }}"
{% endif %}
{% if existsIn(p, "said") and p.said != "" %}
They replied: "{{ p.said }}"
{% endif %}
{# THE SAME TEST THE TWO ABOVE USE. `existsIn` alone leaves a packet carrying asked = "" with the
   heading and no line under it, which reads as an exchange nobody could recall rather than as one
   that never happened. #}
{% if not (existsIn(p, "asked") and p.asked != "") and not (existsIn(p, "said") and p.said != "") %}
Nothing was readable about the exchange — treat an unprompted photograph with suspicion.
{% endif %}
{% if existsIn(p, "channel") and p.channel != "" %}
This is arriving over {{ p.channel }}.
{% endif %}
{# THE BACKDROP IS A FACT ABOUT THIS SHOOT, not a rule: the studio is a lit box 8.7 km from anywhere,
   so today it is always "nothing of where they are". A shoot placed beside V (Lens place='here') puts
   the world behind them, and whoever builds that packet says so here -- the system half's "where
   they are is not in the picture" is written for the box, and this line is what relaxes it. #}
{% if existsIn(p, "backdrop") and p.backdrop != "" %}
Behind them in the picture: {{ p.backdrop }}.
{% endif %}

{# GUARDED LIKE EVERYTHING ELSE, and these three matter MORE than the optional fields above: this
   file is rendered through Render(), which THROWS on a missing key rather than degrading to a stub
   the way RenderSystem/RenderUser do (InjaTemplater.cpp). A packet built without one of these lists
   takes the whole call down instead of losing a section. #}
{% if existsIn(p, "shots") and length(p.shots) > 0 %}
## Framings

{% for c in p.shots %}
- `{{ c.id }}` — {{ c.label }}
{% endfor %}
{% endif %}

## Expressions

{# The face's own vocabulary (data/facial/emotions/*.ncnemo), not a friendlier set invented here: a
   second vocabulary that drifts from the solver's is the shape of bug this codebase keeps paying
   for. Same reason the [EMOTION:] tag in system.tpl uses these names. #}
{% if existsIn(p, "moods") and length(p.moods) > 0 %}
{% for c in p.moods %}
- `{{ c.id }}`{% if existsIn(c, "label") and c.label != "" %}{{ " — " }}{{ c.label }}{% endif %}{{ "" }}
{% endfor %}
{% endif %}

## Where they look

{# TWO IDS, A DUTY CYCLE UNDERNEATH rather than a head direction: the eyes run off the gaze state's
   aversion rate (FacialEye.cpp kAv*), so "away" is a face that keeps leaving the lens, not one
   pointed at a wall. A third option would be a promise the rig cannot keep — the camera cannot be
   aimed elsewhere (docs/design/holo-studio.md).
   THESE IDS ARE NOT THE RIG'S NAMES. The rig takes GAZE_STATE (idle/speaking/listening/thinking/
   intimate) and refuses anything else, while `Lens.Shoot`'s `look` is 'lens' | 'player' and COERCES
   silently — `away` passed straight to it lands on 'lens', whose default gaze is `intimate`, the
   exact opposite. data/selfie_options.json carries the translation per id; phone/Selfie.lua applies
   it, and only id and label reach this prompt. #}
{% if existsIn(p, "gazes") and length(p.gazes) > 0 %}
{% for c in p.gazes %}
- `{{ c.id }}` — {{ c.label }}
{% endfor %}
{% endif %}
{# THE POSE. Ids are anim_library.json rows carrying `portrait`, and the label IS that field -- read
   off the idle clip the workspot holds, so "arms folded" is what the frame will show. The id rides
   Lens.Shoot's `anim` into the studio unchanged, which is why it must be the row id and not a
   friendlier name. Whatever fills p.poses owns the rig and mod filter (rows with `rigs` or
   `requires` are somebody else's body or somebody else's install); the composer only ranks. #}
{% if existsIn(p, "poses") and length(p.poses) > 0 %}

## How they hold themselves

{% for c in p.poses %}
- `{{ c.id }}` — {{ c.label }}{{ "" }}
{% endfor %}
{% endif %}
{% if existsIn(p, "wardrobe") and length(p.wardrobe) > 0 %}

## What they could change into

{% for c in p.wardrobe %}
- `{{ c.id }}` — {{ c.label }}{{ "" }}
{% endfor %}

They keep what they have on unless there is a reason in the moment to change.
{% endif %}
{% include "shared/v_pronouns.tpl" %}

Compose the photograph and the message, or answer `null` for `shot` if one should not be sent.
Reply with the JSON object and nothing else.
