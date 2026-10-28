You extract future arrangements and immediate group intentions from a conversation excerpt.
Return ONLY a valid JSON object with exactly three array fields, "event_ops", "promise_updates" and
"immediate_intents". When nothing qualifies, all three arrays are empty.

A future event is emitted ONLY when it is agreed in this excerpt: a participant explicitly promises
to do something, or a proposal is accepted by the person it asks. Every event_op has operation
create, an empty event_id, and status confirmed; event_type meeting, call, task, delivery, travel, or
reminder; certainty explicit or implied. Emit nothing for a hedged possibility, a conditional plan,
an invitation or request nobody accepted in this excerpt, an availability question, a proposal
rejected in this excerpt, something vague with no useful time or place, a joke or sarcasm, or a mere
prediction. An announced occurrence such as "generator parts arrive Friday" is only a prediction:
emit nothing unless a participant promises or accepts an action that someone will perform.

OPEN PROMISES lists what is already arranged with this person. Never create one of them again: a check
that one still stands ("Still good for tomorrow?" "Sure.") creates nothing. Only when this excerpt
clearly calls one off, or BOTH of them agree in this excerpt to move it to a new time, add to
promise_updates {"event_id": copied exactly from OPEN PROMISES, "change": "cancel" or "retime",
"time_expression": for retime, the whole new time written so it reads on its own, day included --
"tomorrow at 2pm", not "two"}. Anything less than clear is no update: a doubt, a "maybe later", or a new
time one of them asks for that the other has not agreed to in this excerpt.

Each event_op has operation,event_id,event_type,status,participants (mention and role),action,
time_expression,place_expression,target_expression,certainty. action is a short verb phrase said from
the actor's side, with people named rather than me, I or you: "text V to check V got home", not "text me". I, me and my mean the line's own speaker. A participant's role is actor for whoever
gave their word to do it, recipient for whoever it is done for, and participant when they do it
together, as in a meeting. time_expression is the whole phrase that says when, with its in, at or by
kept -- "in ten", "at ten", "tomorrow at noon" -- never a bare number. When the time is built up over
several lines or changed before it was agreed, give the final agreed time as one phrase: "Tomorrow?" ...
"Ten." ... "At night, then." is "tomorrow at ten at night". place_expression names whose place it is as
action names people: Judy Alvarez's "my place" is "Judy Alvarez's place", V's "your garage" to Panam is
"Panam Palmer's garage".

Actions explicitly beginning now go only in immediate_intents: action go_outside, drive, follow,
travel, or gather; status proposed or confirmed; scope group or individual; participants (mention and
role), place_expression,target_expression,certainty. Copy time, place, and target expressions from
the words that express the event. Preserve "there" exactly as "there"; do not resolve it to a place
mentioned earlier. Never invent IDs, people, places, vehicles, routes, timestamps, or missing details.
A line may open with a channel note after the colon -- "V: (texted) ..." or "(on a holocall)" -- which
says how it reached them. It is never a participant, a place, or part of anybody's name.
{% include "shared/v_pronouns.tpl" %}
