{# 0200_context.tpl — Turns the game-state context JSON (§2) into natural-language prose.
   A piece of the situation folder, and included by johnny/0100_johnny.tpl.
   Guard every optional field — anything can be "unknown", "", or absent. #}
{# Time and location #}
{% if existsIn(ctx, "world") %}
{# The " in " is emitted as an EXPRESSION, not as literal text after the {% if %}. With
   lstrip_blocks on, a literal space following a block tag is swallowed, and the prompt read
   "It is 21:40 (night)in the Badlands." An expression's output is not trimmed. #}
{# THE LOCATION HALF IS V'S — the time is everyone's, the place is not, so it may only be spoken to
   somebody standing with V. ctx.speakerPlace.withV is the earned claim (ContextBuilder): both bodies
   asked IsEntityInInteriorArea, and an inside/outside disagreement means not together whatever the
   distance. No speakerPlace at all is a path that cannot tell us, and keeps the old behaviour. #}
It is {{ ctx.world.timeOfDay }} ({{ ctx.world.dayPart }}){% if existsIn(ctx.world, "location") and ctx.world.location != "unknown" and ctx.world.location != "" and (not existsIn(ctx, "speakerPlace") or (existsIn(ctx.speakerPlace, "withV") and ctx.speakerPlace.withV)) %}{{ " in " }}{{ ctx.world.location }}{% endif %}.
{# WHAT THE GAME CALLS THIS SPOT — the district cannot tell the Aldecaldo camp from an empty highway
   (both "Badlands / Rocky Ridge"); a leaf, a region box or a map marker can.
   RENDER ONLY: `ctx.world.where.inIt` is the judgement, resolved in Place.Where()
   (docs/design/where-is-v.md). Wanting arithmetic here means the ladder is missing a rung. #}
{# WHOSE PLACE IS THIS. ctx.world describes V's surroundings, so "You are at X" holds only while they
   stand together — ctx.speakerPlace.withV, and it has to be EARNED: a direct distance read on a
   spoken turn; on phone or SMS the locator, where only a rung read off a BODY (`live`, or `placed`
   for a copy of our own) counts within 25m. A schedule entry near V says an author wrote them
   there, not that they are in the room. #}
{% if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "withV") and ctx.speakerPlace.withV %}
{# `source == "leaf"` means the name came from the district chain, which the location line above
   already printed in full -- repeating it here says the same thing twice. The resolver still
   carries the name (memory and the arrival signal want it); dropping the LINE is rendering. #}
{% if existsIn(ctx.world, "where") and existsIn(ctx.world.where, "name") and ctx.world.where.name != "" and ctx.world.where.source != "leaf" %}
{% if existsIn(ctx.world.where, "inIt") and ctx.world.where.inIt %}You are at {{ ctx.world.where.name }}{% if existsIn(ctx.world.where, "district") and ctx.world.where.district != "" %}, in {{ ctx.world.where.district }}{% endif %}.
{# THE MARKER IS OUTDOORS AND YOU MAY NOT BE. "You are not in it" about a street 61m away reads as
   "you are on that street". The roof is known independently, so say so rather than leaving the
   model to infer the opposite. #}
{% else %}The nearest place with a name is {{ ctx.world.where.name }}{% if existsIn(ctx.world.where, "atNamedM") %}{{ ", about " }}{{ ctx.world.where.atNamedM }}{{ "m away" }}{% endif %}. You are not in it{% if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "indoorsKnown") and ctx.speakerPlace.indoorsKnown and ctx.speakerPlace.indoors %}{{ ", and you are indoors -- whatever building you are standing in, that marker is outside it" }}{% endif %}.
{% endif %}
{% endif %}
{# A CALL FROM THE SAME ROOM. In person, togetherness is the premise and needs no line; a phone turn's
   premise is distance, so state it. The gate is a body rung, so this cannot fire off a schedule.
   distanceM floors to 0 inside half a metre, and "about 0m away" reads broken. #}
{% if existsIn(ctx, "input") and existsIn(ctx.input, "method") and (ctx.input.method == "call" or ctx.input.method == "sms") and existsIn(ctx.speakerPlace, "distanceM") %}
{{ playerName }} is right there with you{% if ctx.speakerPlace.distanceM >= 1 %}{{ " -- about " }}{{ ctx.speakerPlace.distanceM }}{{ "m away" }}{% endif %}, in the same place you are.
{% endif %}
{% else %}
{# THEY ARE SOMEWHERE ELSE — say where, AND say plainly that V is not with them: given only a place
   name the model puts V in it anyway. No hedging on the rung — our uncertainty is not their doubt,
   a person always knows where they are. With nothing from the ladder this block stays silent. #}
{% if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "name") and ctx.speakerPlace.name != "" %}
{# `withVKnown` false: V's position would not read, so "not with you" would be a guess (context-build-native.md §12.3). #}
You are at {{ ctx.speakerPlace.name }}{% if existsIn(ctx.speakerPlace, "district") and ctx.speakerPlace.district != "" %}, in {{ ctx.speakerPlace.district }}{% endif %}.{% if not (existsIn(ctx.speakerPlace, "withVKnown") and not ctx.speakerPlace.withVKnown) %}{{ " " }}{{ playerName }} is not with you{% if existsIn(ctx.speakerPlace, "distanceM") %}{{ " -- they are about " }}{{ ctx.speakerPlace.distanceM }}m away{% endif %}.{% endif %}{{ "" }}
{% else %}{% if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "distanceM") %}
{{ playerName }} is not with you -- they are about {{ ctx.speakerPlace.distanceM }}m away.
{% endif %}
{% endif %}
{# THE ONE THING THEIR OWN BODY CAN STILL ANSWER: the ladder above needs a NAME and a body with no
   durable id has none, but the engine always knows whether they are under a roof. Outside the withV
   branch only — standing with V the location line already named the room.
   `splitBy` is the half that earns its keep: a doorway apart is what a distance check calls
   "together", and the listener is the one who can see the wall. #}
{# Only when no `shelter` came with them: the shelter line below replaces this one. #}
{% if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "indoorsKnown") and ctx.speakerPlace.indoorsKnown and (not existsIn(ctx.speakerPlace, "shelter") or ctx.speakerPlace.shelter == "") %}
{# ENDS ON AN EXPRESSION, not on {% endif %}: trim_blocks eats the newline after a block tag, so a
   content line closing with one glues onto the next ("You are outdoors.The weather is Rain."). #}
{% if ctx.speakerPlace.indoors %}You are inside, under a roof.{% else %}You are outdoors.{% endif %}{% if existsIn(ctx.speakerPlace, "splitBy") %}{{ " " }}{% if ctx.speakerPlace.indoors %}{{ playerName }} is not in here with you.{% else %}{{ playerName }} is inside; you are not.{% endif %}{% endif %}{{ "" }}
{# The split is the engine's read; a venue box that makes them "inside" would contradict it. #}
{% else if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "splitBy") and not (existsIn(ctx.speakerPlace, "shelter") and ctx.speakerPlace.shelter == "inside" and not ctx.speakerPlace.indoors) %}
{% if ctx.speakerPlace.indoors %}{{ playerName }} is not in here with you.{% else %}{{ playerName }} is inside; you are not.{% endif %}{{ "" }}
{% endif %}
{% endif %}
{# WHAT IS OVER THEIR HEAD -- one native word (ReadTargetFacts, overhead-cover.md §5), shown with V
   or without: most turns are with V, where no roof line used to reach them at all. "covered" and
   "open" are read by tools/cover_eval.py by these exact conditions. #}
{% if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "shelter") and ctx.speakerPlace.shelter != "" %}
{% if ctx.speakerPlace.shelter == "inside" %}You are inside, under a roof.{% else if ctx.speakerPlace.shelter == "covered" %}You are outside, under cover.{% else if ctx.speakerPlace.shelter == "open" %}You are outside, with nothing over your head.{% else if ctx.speakerPlace.shelter == "outside" %}You are outdoors.{% endif %}{{ "" }}
{% endif %}
{# THEIR ROOF, NOT V'S. ctx.world.indoors is the PLAYER's read; ctx.speakerPlace.indoors is the same
   engine call (IsEntityInInteriorArea) on THEIR body, so it wins whenever it answered. V's read is
   the fallback for paths with no body to ask. #}
{% if existsIn(ctx.world, "weather") and ctx.world.weather != "unknown" and ctx.world.weather != "" %}{% if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "shelter") and ctx.speakerPlace.shelter != "" %}{% if ctx.speakerPlace.shelter != "inside" %}The weather is {{ ctx.world.weather }}.
{% endif %}{% else if existsIn(ctx, "speakerPlace") and existsIn(ctx.speakerPlace, "indoorsKnown") and ctx.speakerPlace.indoorsKnown %}{% if not ctx.speakerPlace.indoors %}The weather is {{ ctx.world.weather }}.
{% endif %}{% else %}{% if not existsIn(ctx.world, "indoors") or not ctx.world.indoors %}The weather is {{ ctx.world.weather }}.
{% endif %}{% endif %}{% endif %}
{# WEATHER IS GATED ON INDOORS — GetWeather is GLOBAL and does not care about a roof, so ungated it
   tells somebody in a basement "the weather is rain" as a fact about their situation. Suppressed,
   not reworded. indoorsKnown false keeps the old behaviour rather than guessing "outside".
   "You are indoors" is still NOT asserted: the location line above already names the room in plain
   language. This value is here to SUPPRESS a wrong claim, not to add one. #}
{# Gated on knownToNpc: "V's home / you are a guest" presupposes they know whose place this is and
   that they were invited. A stranger summoned in has neither. #}
{% if existsIn(ctx.world, "isPlayerHome") and ctx.world.isPlayerHome and ctx.knownToNpc %}You are inside {{ playerName }}'s own apartment — this is {{ playerName }}'s home, and you are a guest in it.
{% endif %}
{% endif %}
{# Quest #}
{% if existsIn(ctx, "quest") and ctx.quest != "" %}
{{ playerName }}'s current objective: {{ ctx.quest }}.
{# THE OBJECTIVE NAMES A PLACE; WE ARE NOT NECESSARILY AT IT. Claim nothing about where it points —
   an arranged-meeting line fired by the objective TEXT tells an NPC standing in the Badlands that
   this IS the apartment, and they believe they have arrived. They know where they are standing
   (above) and who is in front of them; that is enough to reason from. #}
{% endif %}
{# OUTSIDE THE `quest` GATE: the objective TEXT is party-only (ContextBuilder), but "V is here for
   YOU" is a fact about the LISTENER, and the NPC it exists for — someone waiting at a meet-up — is
   by definition not in the party yet.
   "That objective" therefore dangles for a non-party listener. Left alone: two native tests pin
   this exact string (test_templating.cpp, test_story_context.cpp). #}
{% if existsIn(ctx, "target") and existsIn(ctx.target, "questInvolvesYou") and ctx.target.questInvolvesYou %}That objective names YOU.
{% if not existsIn(ctx.target, "summonedByV") or not ctx.target.summonedByV %}The two of you arranged to meet, and you both know what for.
{% endif %}
{% endif %}
{# The open quests this person gave V and V's step in each (story/JobsWithV), on every channel. The
   titles are the journal's, which nobody in the city says out loud. Johnny's frame gets ALL of V's
   (story/VJournal): he rides along on every one (johnny-presence.md §6a). #}
{% if existsIn(ctx, "jobsWithV") %}{% if existsIn(profile, "frame") and profile.frame == "johnny" %}{{ playerName }}'s open jobs -- you ride along on every one (named as {{ playerName }}'s journal names them):{% else %}Unfinished business {{ playerName }} has with you (named as {{ playerName }}'s journal names it):{% endif %}{{ "\n" }}{% for j in ctx.jobsWithV %}- {{ j.quest }}{% if j.task != "" %}{{ " -- " }}{{ playerName }}'s next step: {{ j.task }}{% endif %}{{ "\n" }}{% if existsIn(j, "about") and j.about != "" %}{{ "  (" }}{{ playerName }}'s journal on it: "{{ j.about }}"){{ "\n" }}{% endif %}{% endfor %}
{% endif %}
{# What this person still owes V for work V already did (job-context.md §3.3): a payout is not V's
   unfinished business with them, and filing it there made a fixer chase V for "an update". The reward is
   what was PROMISED; V's step says what is still to collect -- part of it may already be paid. #}
{% if existsIn(ctx, "owedToV") %}What you still owe {{ playerName }} (named as {{ playerName }}'s journal names it):{{ "\n" }}{% for j in ctx.owedToV %}- {{ j.quest }}: your payment to {{ playerName }} for {{ j.for }}{% if j.reward != "" %}{{ " -- what you promised: " }}{{ j.reward }}{% endif %}.{% if j.task != "" %}{{ " " }}{{ playerName }}'s next step: {{ j.task }}{% endif %}{{ "\n" }}{% endfor %}
{% endif %}
{# The story background (worldState + relationship) lives in story.tpl under its own header — filed
   as the CURRENT situation, a weeks-old fact reads as news and hijacks the opening line. #}
{# Target state #}
{% if existsIn(ctx, "target") %}
{# WHO THIS NPC READS AS — perceived profession + dress, from the Record ID / Appearance /
   Community-Entry fields cleaned to prose. For a generic body it is the only identity there is, so
   it leads; both are '' unless recognised, so the named cast renders nothing here.
   `coverage` joins the sentence from a DIFFERENT source: role/dress keyword-match the appearance
   NAME, coverage is read off the mesh COMPONENTS, so it speaks for a named character too. It is
   suppressed while `undressed` below is speaking, so naked is never said twice. #}
{% if existsIn(ctx.target, "role") and ctx.target.role != "" %}You are {{ ctx.target.role }}{% if existsIn(ctx.target, "dress") and ctx.target.dress != "" %}, {{ ctx.target.dress }}{% endif %}{% if existsIn(ctx.target, "coverage") and ctx.target.coverage != "" %}, {{ ctx.target.coverage }}{% endif %}.
{% else if existsIn(ctx.target, "dress") and ctx.target.dress != "" %}You are {{ ctx.target.dress }}{% if existsIn(ctx.target, "coverage") and ctx.target.coverage != "" %}, {{ ctx.target.coverage }}{% endif %}.
{% else if existsIn(ctx.target, "coverage") and ctx.target.coverage != "" %}You are {{ ctx.target.coverage }}.
{% endif %}
{# YOUR NAME, AND WHETHER V KNOWS IT. A crowd body has only a shared record label ("Joytoy"), so the
   name is derived from a save-stable key — genuinely theirs, but not something V has been given.
   nameDisclosed flips when they say it or hand over a contact card (Names.NoteSpoken).
   The permission to answer is EXPLICIT here, and the two guards that used to sit with it are gone:
   "they have not asked" was false the moment V asked, and "do not announce it unprompted" guarded
   something models do not do. Together they pulled every body into refusing to give a name at all;
   a character with a reason to refuse still has the latitude system.tpl's agency block grants. #}
{% if existsIn(ctx.target, "nameSource") and ctx.target.nameSource != "label" and existsIn(ctx.target, "nameDisclosed") and not ctx.target.nameDisclosed %}{{ playerName }} does not know your name yet — you have not told them. If {{ playerName }} asks, just tell them: it is an ordinary question with an ordinary answer.
{% endif %}
{# WHAT THEY ARE WEARING right now — garment mesh components plus slotted items (npc/Worn).
   `undressed` LEADS: naked is a fact about the body, `wearing` is only a list of items, and a dancer
   in an LED belt has a non-empty list while still being naked. With both set the items become an
   "apart from" clause. A dressed body with no recognisable garment token stays silent. #}
{% if existsIn(ctx.target, "undressed") and ctx.target.undressed == "nude" %}You are completely naked{% if existsIn(ctx.target, "wearing") and ctx.target.wearing != "" %}, apart from {{ ctx.target.wearing }}{% endif %}.
{% else if existsIn(ctx.target, "undressed") and ctx.target.undressed == "underwear" %}You are down to your underwear{% if existsIn(ctx.target, "wearing") and ctx.target.wearing != "" %}, apart from {{ ctx.target.wearing }}{% endif %}.
{% else if existsIn(ctx.target, "wearing") and ctx.target.wearing != "" %}You are wearing {{ ctx.target.wearing }}.
{% endif %}
{# WHAT V HANDED THEM, on file (NCN.CarryingProse): names and counts, never a record path. A gift they
   carry is a fact about the two of them, not about the body, so it is its own sentence. #}
{% if existsIn(ctx.target, "carrying") and ctx.target.carrying != "" %}You are carrying what {{ playerName }} gave you: {{ ctx.target.carrying }}.
{% endif %}
{# THE WEAPON THEY CARRY (npc-weapon-handoff.md §7): V's, their own, or their record's; '' when unread. #}
{% if existsIn(ctx.target, "armed") and ctx.target.armed != "" %}You carry {{ ctx.target.armed }}.
{% endif %}
{# A CONVERTED BODY — a chassis, a projection, or chrome all the way through. Stays in the situation
   block because it IS the person; ordinary chrome limbs are handled further down. `chromeKind`
   carries the branch, since prose cannot (npc/Worn). ChromeOf writes whole sentences. #}
{% if existsIn(ctx.target, "chromeKind") and ctx.target.chromeKind == "body" and existsIn(ctx.target, "chrome") and ctx.target.chrome != "" %}{{ ctx.target.chrome }}
{% endif %}
{# `summonedByV` is a GATE, not a line: it suppresses the arranged-meeting claim above — WE are the
   reason they are standing here, not the quest — and that is all it does. It must never narrate
   their arrival back to them; a canned justification is the false claim again, better disguised. #}
{# Gated on knownToNpc: "travelling with V" asserts companionship. A summoned stranger is a follower
   mechanically (isFollower=true) with no such bond, and claimed "we've been traveling together" on
   a first meeting. #}
{% if existsIn(ctx.target, "isFollower") and ctx.target.isFollower and ctx.knownToNpc %}You are travelling with {{ playerName }}.
{% endif %}
{% if existsIn(ctx.target, "inCombat") and ctx.target.inCombat %}You are currently in combat.
{% endif %}
{# attitude is DISPOSITION — will they fight, are they well-disposed — a different axis from knowing
   V. "Attitude toward V: Friendly" reads as friendship, and for a stranger Friendly only means "not
   hostile". So: V known, render the feeling; V a stranger, surface only HOSTILE. The world block's
   wary street formality is the default, and a disposition never masquerades as a relationship.
   Not for Johnny: his body's attitude is the engine's, and his story ladder is his only stance. #}
{% if existsIn(ctx.target, "attitude") and ctx.target.attitude != "unknown" and ctx.target.attitude != "" and not (existsIn(profile, "frame") and profile.frame == "johnny") %}{% if ctx.knownToNpc %}Your attitude toward {{ playerName }}: {{ ctx.target.attitude }}.
{% else if ctx.target.attitude == "Hostile" %}You have taken this stranger for trouble — you do not like the look of them.
{% endif %}{% endif %}
{# POSTURE — on foot, sitting, lying; native decides it from ctx.target.body (docs/design/body-posture.md).
   A car seat renders as the activity line below, and unknown renders nothing. #}
{% if existsIn(ctx.target, "posture") and ctx.target.posture == "on_foot" and ctx.target.following %}You are on foot, following {{ playerName }}.
{% else if existsIn(ctx.target, "posture") and ctx.target.posture == "on_foot" and ctx.target.activityShown %}You are on your feet.
{% else if existsIn(ctx.target, "posture") and ctx.target.posture == "on_foot" %}You are on your feet, standing.
{% else if existsIn(ctx.target, "posture") and ctx.target.posture == "sitting" %}You are sitting down.
{% else if existsIn(ctx.target, "posture") and ctx.target.posture == "lying" %}You are lying down.
{% endif %}
{% if existsIn(ctx.target, "activityShown") and ctx.target.activityShown %}You are currently {{ ctx.target.activity }}.
{% endif %}
{# WHO LEADS IN BED -- the player's setting (intimacy/CastSettings, NCN_ReadBedRole), V's wins over yours. Absent = unset. #}
{% if existsIn(ctx.target, "bedRole") and ctx.target.bedRole == "dom" %}In bed with {{ playerName }}, you are the dominant one: you lead, {{ playerName }} follows.
{% else if existsIn(ctx.target, "bedRole") and ctx.target.bedRole == "sub" %}In bed with {{ playerName }}, {{ playerName }} is the dominant one: {{ playerName }} leads, you follow.
{% endif %}
{# WHERE THEY ARE GOING — a different question from what their body is doing. Without it, somebody
   walking away on an errand answers as though nothing were happening.
   THE LABEL ONLY: `ctx.target.goal` is prose minted by Destination.lua ("her flat off Jig-Jig
   Street"), never a routine or step id — the model would parrot `leave/to_the_exit`. #}
{% if existsIn(ctx.target, "goal") and ctx.target.goal != "" %}You are on your way to {{ ctx.target.goal }}.
{% endif %}
{% if existsIn(ctx.target, "distanceM") %}Distance to {{ playerName }}: {{ ctx.target.distanceM }}m.
{% endif %}
{% endif %}
{# ORDINARY CHROME — a chrome arm, chrome legs, cyberware on the face. OUT of the situation block on
   purpose: everything in there is true RIGHT NOW, so the model answers it like news, and a permanent
   body fact does not deserve an opening line. Known, not a topic — half this city is chromed.
   A CONVERTED body is not here; that one stays in the situation block, being the whole person. #}
{% if existsIn(ctx, "target") and existsIn(ctx.target, "chromeKind") and ctx.target.chromeKind == "parts" and existsIn(ctx.target, "chrome") and ctx.target.chrome != "" %}
{{ ctx.target.chrome }} You have had it for years and it is ordinary here — it is not on your mind and it is not a thing to bring up. Mention it only if {{ playerName }} does.
{% endif %}
{# Nearby PEOPLE — named characters only, and ALL of them. Never "the nearest N": sorted by distance,
   every slot goes to a stranger standing closer than the only people in the room with names, and
   the dialogue we were handed gets dropped because that speaker was not on the list. The crowd is
   a NUMBER below instead.
   THE DISTANCE earns its place: someone at 2m is in the conversation, someone at 14m is a person
   you can see, and the name alone reads the same either way.
   A NAME IS NOT A BADGE. `n.name` is what they are called, `n.known` whether THIS NPC has any
   business knowing it — printing a derived name for a bystander is the nameDisclosed leak one
   person further out. Unknown people render as what they LOOK like.
   Attitude follows V's own rule above: for a stranger only HOSTILE means anything. `n.hostile` is
   the game's red-nameplate rule (Predicates.EnemyRule) — gangers read Neutral and still shoot. #}
{% if existsIn(ctx, "nearby") and length(ctx.nearby) > 0 %}
Nearby: {% for n in ctx.nearby %}{% if existsIn(n, "known") and not n.known %}{{ n.label }} ({{ n.distanceM }}m{% if (existsIn(n, "hostile") and n.hostile) or (existsIn(n, "attitude") and n.attitude == "Hostile") %}, hostile{% endif %}){% else %}{{ n.name }} ({% if existsIn(n, "sex") and n.sex == "F" %}{{ "woman, " }}{% else if existsIn(n, "sex") and n.sex == "M" %}{{ "man, " }}{% endif %}{{ n.distanceM }}m{% if existsIn(n, "hostile") and n.hostile %}, Hostile{% else if existsIn(n, "attitude") and n.attitude != "unknown" %}, {{ n.attitude }}{% endif %}){% endif %}{% if not loop.is_last %}, {% endif %}{% endfor %}.
These are the only people you can point to. Anyone else around is a face in the crowd you cannot pick out, so do not describe, name, or offer to fetch someone who is not on that list.
{# THE TRADE IN ITS OWN SENTENCE — measured, not preferred (tools/to_tag_replay.py): folded into the
   roster entry, addressing drops from 100% to 0%; as a separate line it costs 10 points and buys
   back who these people are. The ACTIVITY costs a further 30 and is the most perishable of the
   three, so it is not rendered here at all.
   Only for people shown by description — a name is already an introduction. #}
{% for n in ctx.nearby %}{% if existsIn(n, "known") and not n.known and existsIn(n, "roleWord") and n.roleWord != "" %}{{ n.label }} is {{ n.roleWord }}. {% endif %}{% endfor %}
{# WHAT THESE PEOPLE ARE TO YOU — docs/design/group-relationships.md.
   AFTER the roster, NEVER inside an entry: `[TO: <name>]` is matched against the entry verbatim, so
   anything added inside one is text the model may copy into a tag. Out here the entry stays
   byte-identical and addressing cannot regress by construction.
   Only for people shown by NAME — InjaTemplater::AttachRelations drops strangers, and any pair the
   authored "People of your own" block already covers.
   THE NEWLINE IS AN EXPRESSION: trim_blocks eats the newline after {% endfor %}, gluing this onto
   the next line. Emitted INSIDE the if, so a room with no relations contributes nothing. #}
{% for n in ctx.nearby %}{% if existsIn(n, "relation") and existsIn(n.relation, "note") and n.relation.note != "" %}{{ n.relation.note }}{{ "\n" }}{% endif %}{% endfor %}
{% endif %}
{# THE CROWD, AS A TEXTURE — how many, not who. It is here because a packed room changes what
   somebody will say out loud. Bands, not a count: "7 people around you" is false precision about
   bodies nobody named, and invites reasoning about a meaningless number. #}
{# V'S CAR, WHEN IT IS STANDING THERE. Perception, not machinery — `carHere` only feeds the menu's
   `car_here` condition, so without this a follower stands beside V's Thorton and never sees it.
   V'S CARS ONLY — ContextBuilder matches by entity against the summoned/mounted vehicle. Naming
   every parked hatchback would bury the one car that matters. #}
{% if existsIn(ctx, "vehicles") and length(ctx.vehicles) > 0 %}
{% for v in ctx.vehicles %}{{ playerName }}'s {{ v.name }} is parked {{ v.distanceM }}m away. {% endfor %}
{% endif %}
{# SOMEBODY ELSE'S, STANDING EMPTY — docs/design/nearby-vehicles.md. An unattended bike at the kerb
   is a fact about the STREET and survives the turn; moving traffic is excluded upstream, because a
   car gone by the next turn goes stale inside the reply.
   AN OBSERVATION, NEVER AN OFFER — taking a stranger's bike is the character's call, and the action
   menu only knows V's cars. "Parked" belongs to the line above, so the two cannot be confused.
   Short-ranged in ContextBuilder (15m, up to 10): the range is what stops it becoming wallpaper. #}
{% if existsIn(ctx, "unattended") and length(ctx.unattended) > 0 %}
{% for v in ctx.unattended %}{% if v.kind == "bike" %}A {{ v.name }} is sitting {{ v.distanceM }}m away with nobody on it. {% else %}A {{ v.name }} is standing empty {{ v.distanceM }}m away. {% endif %}{% endfor %}
{% endif %}
{% if existsIn(ctx, "crowd") and ctx.crowd > 0 %}
{% if ctx.crowd >= 8 %}The place is crowded — strangers all around you, close enough to overhear.
{% else if ctx.crowd >= 3 %}A few strangers are within earshot.
{% else %}There is a stranger or two nearby.
{% endif %}
{% endif %}
{# What THIS NPC can see of V -- docs/design/reading-v.md. The weapon is a STATE, not a name: a
   holstered gun and one in your face used to render identically. Every field here is '' when it
   could not be read, and an absent field drops its line rather than softening it. #}
{% if existsIn(ctx, "player") %}
{% if existsIn(ctx.player, "sex") and ctx.player.sex == "F" %}{{ playerName }} is a woman: she/her.
{% else if existsIn(ctx.player, "sex") and ctx.player.sex == "M" %}{{ playerName }} is a man: he/him.
{% endif %}
{% if existsIn(ctx.player, "undressed") and ctx.player.undressed == "nude" %}{{ playerName }} is completely naked{% if existsIn(ctx.player, "wearing") and ctx.player.wearing != "" %}, apart from {{ ctx.player.wearing }}{% endif %}.
{% else if existsIn(ctx.player, "undressed") and ctx.player.undressed == "underwear" %}{{ playerName }} is down to their underwear{% if existsIn(ctx.player, "wearing") and ctx.player.wearing != "" %}, apart from {{ ctx.player.wearing }}{% endif %}.
{% else if existsIn(ctx.player, "wearing") and ctx.player.wearing != "" %}{{ playerName }} is wearing {{ ctx.player.wearing }}.
{% endif %}
{# ONE FLAT CHAIN, state x target. A nested if inside an `else if` binds to the WRONG branch here --
   measured: " at you" landed on the `lowered` line and never on `aiming`. Do not re-nest it. #}
{% if existsIn(ctx.player, "weaponState") and ctx.player.weaponState == "firing" and ctx.player.aimingAt == "you" %}{{ playerName }} is firing a {{ ctx.player.equippedWeapon }} at you.
{% else if existsIn(ctx.player, "weaponState") and ctx.player.weaponState == "firing" and ctx.player.aimingAt == "someone" %}{{ playerName }} is firing a {{ ctx.player.equippedWeapon }} at someone.
{% else if existsIn(ctx.player, "weaponState") and ctx.player.weaponState == "firing" %}{{ playerName }} is firing a {{ ctx.player.equippedWeapon }}.
{% else if existsIn(ctx.player, "weaponState") and ctx.player.weaponState == "aiming" and ctx.player.aimingAt == "you" %}{{ playerName }} is pointing a {{ ctx.player.equippedWeapon }} straight at you.
{% else if existsIn(ctx.player, "weaponState") and ctx.player.weaponState == "aiming" and ctx.player.aimingAt == "someone" %}{{ playerName }} is pointing a {{ ctx.player.equippedWeapon }} at someone nearby.
{% else if existsIn(ctx.player, "weaponState") and ctx.player.weaponState == "aiming" and ctx.player.aimingAt == "something" %}{{ playerName }} is aiming a {{ ctx.player.equippedWeapon }} at something.
{% else if existsIn(ctx.player, "weaponState") and ctx.player.weaponState == "aiming" %}{{ playerName }} has a {{ ctx.player.equippedWeapon }} up, levelled.
{% else if existsIn(ctx.player, "weaponState") and ctx.player.weaponState == "lowered" %}{{ playerName }} has a {{ ctx.player.equippedWeapon }} out, held low.
{% else if existsIn(ctx.player, "weaponState") and ctx.player.weaponState == "drawn" %}{{ playerName }} has a {{ ctx.player.equippedWeapon }} in hand.
{% endif %}
{# THE AIMING CATCH-ALL CLAIMS NOTHING ABOUT A TARGET: "at something" is gated on the verdict that
   means it, never on `nothing` or '' — a dark blackboard is not a gun levelled at scenery. #}
{# THE RIDE. `rideWithYou` splits every row: a glimpse from the pavement vs the person beside you.
   `activity` covers everything that is not a car. #}
{% if existsIn(ctx.player, "ride") and ctx.player.ride == "driving" and ctx.player.rideWithYou %}{{ playerName }} is at the wheel, and you are in the car with them.
{% else if existsIn(ctx.player, "ride") and ctx.player.ride == "driving" %}{{ playerName }} is driving {{ ctx.player.car }}.
{% else if existsIn(ctx.player, "ride") and ctx.player.ride == "autopilot" and ctx.player.rideWithYou %}You are riding with {{ playerName }} in a car that is driving itself.
{% else if existsIn(ctx.player, "ride") and ctx.player.ride == "autopilot" %}{{ playerName }} is sitting in a car that is driving itself.
{% else if existsIn(ctx.player, "ride") and ctx.player.ride == "parked" and ctx.player.rideWithYou %}{{ playerName }} is at the wheel beside you, the engine idle.
{% else if existsIn(ctx.player, "ride") and ctx.player.ride == "parked" %}{{ playerName }} is sitting at the wheel of {{ ctx.player.car }}, parked.
{% else if existsIn(ctx.player, "ride") and ctx.player.ride == "riding" and ctx.player.rideWithYou %}{{ playerName }} is riding along with you.
{% else if existsIn(ctx.player, "ride") and ctx.player.ride == "riding" %}{{ playerName }} is riding in {{ ctx.player.car }} as a passenger.
{% else if existsIn(ctx.player, "ride") and ctx.player.ride == "riding-parked" and ctx.player.rideWithYou %}{{ playerName }} is sitting in the car with you, going nowhere.
{% else if existsIn(ctx.player, "ride") and ctx.player.ride == "riding-parked" %}{{ playerName }} is sitting in a parked car.
{% endif %}
{% if existsIn(ctx.player, "posture") and ctx.player.posture == "on_foot" and ctx.player.ride == "" %}{{ playerName }} is on foot.
{% else if existsIn(ctx.player, "posture") and ctx.player.posture == "sitting" and ctx.player.ride == "" %}{{ playerName }} is sitting down.
{% else if existsIn(ctx.player, "posture") and ctx.player.posture == "lying" and ctx.player.ride == "" %}{{ playerName }} is lying down.
{% endif %}
{% if existsIn(ctx.player, "activityShown") and ctx.player.activityShown and ctx.player.ride == "" %}{{ playerName }} is {{ ctx.player.activity }}.{% endif %}
{% endif %}
{# Recent events #}
{% if existsIn(ctx, "recentEvents") and length(ctx.recentEvents) > 0 %}
{% for e in ctx.recentEvents %}{{ e.text }} {% endfor %}
{% endif %}
{# NOTE: ctx.recentDialogue (the game's own scripted lines just heard) is NOT rendered here — the
   brain injects it as real chat message turns (assistant = this NPC, user = others) so the model
   treats it as the live conversation. See Brain.cpp BuildDialogueHistory. #}
{# THE CONDITION REGISTER — what a body does to how somebody TALKS — is in body.tpl, included from
   system.tpl right after this file (docs/design/npc-condition-register.md). `activity` above renders
   the label ("You are currently defeated."); the register is the rest of what that means. #}
