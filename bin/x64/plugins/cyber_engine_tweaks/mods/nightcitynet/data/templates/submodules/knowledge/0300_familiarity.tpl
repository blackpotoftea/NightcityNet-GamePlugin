{# HOW WELL THEY KNOW V — stranger / acquaintance / known, in its own partial so each tier is worded
   in one place. Renders every turn, gated on the tier alone and never on hasMemory: a canon
   character's training data insists they already know V, so the stranger negative has to be stated
   outright, and gated on memory it vanishes exactly when a first-meet scene injects dialogue.
   ctx.familiarity / ctx.knownToNpc come from InjaTemplater::BuildFamiliarity over the facts above.
   A phase that names its own player (profile.player) owns that relationship in its sheet: the rung
   is V's, and alive Alt was told she "had never met" Johnny (profile-phases.md §10). #}
{% if not (existsIn(profile, "player") and profile.player != "") %}{% include "submodules/knowledge/familiarity.tpl" %}{% endif %}
