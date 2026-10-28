# Memory packs: give someone a past

Advanced. A memory pack is a small text file that gives a person a past with you before you ever
play it: things they remember, things you said to each other, a promise you made, how they feel
about you. Load it, and the next time they talk, text or call, it is part of what they know.

Use it to give a character you kept a history, or to set up a debt, a favour or a falling-out the
game never had.

## What a pack can hold

For each person:

| Part | What it is | Example |
|---|---|---|
| **memories** | Things they remember, in their own words ("I", "me") | "I fronted V a Nekomata for 4,000 eddies." |
| **lines** | Things said between you, or between them and someone else | V: "Give me a week." |
| **promises** | Something you promised them, or they promised you, with when it is due | V brings the Nekomata in 2 days |
| **summary** | A short note on where things stand between you | "Wilson is waiting on V's money." |

And between any two people, **relations**: how well they know each other and how they feel. You
can also say what one is to the other, a friend or family for example.

## An example

Save this as `wilson-nekomata.json`:

```json
{
  "id": "wilson-nekomata",
  "kind": "backstory",
  "people": [{
    "npcId": "wilson",
    "memories": [
      { "text": "I fronted V a Tsunami Nekomata off my own rack, 4,000 eddies, on V's word that V would pay me back.",
        "ago": "5 days", "participants": ["V"], "importance": 0.8, "emotion": "anxious" }
    ],
    "lines": [
      { "who": "V", "to": "wilson", "text": "Give me a week. You'll have the Nekomata or the cash.", "ago": "5 days" },
      { "who": "wilson", "to": "V", "text": "A week, then. Don't make me regret this one.", "ago": "5 days" }
    ],
    "promises": [
      { "by": "V", "what": "pay Wilson the 4,000 or bring back the Nekomata", "kind": "delivery",
        "due": "in 2 days", "ago": "5 days" }
    ]
  }]
}
```

Once loaded, Wilson brings the money up when you talk to him. When reaching out is on, he may also
text you about it on his own.

## The fields

**The pack**

| Field | What to write |
|---|---|
| `id` | A name for the pack: letters, digits, `_`, `.` and `-` only. You use it to remove the pack later |
| `kind` | `backstory` |
| `people` | One entry per person |
| `relations` | Optional. See [Relations](#relations) |

**A person**

| Field | What to write |
|---|---|
| `npcId` | Who it is. See [Finding someone's id](#finding-someones-id) |
| `memories` | A list. Each has `text`, and optionally `ago`, `participants` (the ids of who was there, `"V"` for you), `importance` (0 to 1, higher is remembered first) and `emotion` (a word: `angry`, `grateful`, …) |
| `lines` | A list. Each has `who` and `to` (ids, `"V"` for you), `text`, and optionally `ago` and `channel`: `in_person`, `text` or `call` |
| `promises` | A list. Each has `what`, `by` (`V`, `them` or `both`), `kind` (`meeting`, `call`, `task`, `delivery`, `travel` or `reminder`), `due`, and `ago` for when it was made |
| `summary` | Optional. One or two sentences |

## Times

Write times in words, counted back from wherever your save is now. The same pack works on any save.

| Write | Means |
|---|---|
| `"6 hours"`, `"3 days"`, `"two weeks"` | That long ago. `"3 days ago"` works too |
| `"long ago"` | Something they have always known, with no date on it |
| nothing, or `"now"` | Just now |
| `"in 2 days"` | For a promise's `due`: two days from now |

Units: minutes, hours, days, weeks, months, years.

## Relations

```json
"relations": [
  { "a": "wilson", "b": "V", "familiarity": "familiar", "sentiment": "warm" },
  { "a": "wilson", "b": "judy", "type": "friend", "mutual": true }
]
```

| Field | Values |
|---|---|
| `familiarity` | `stranger`, `aware`, `acquaintance`, `familiar`, `friend`, `close`, `confidant` |
| `sentiment` | `hated`, `disliked`, `neutral`, `warm`, `loyal` |
| `type` | `friend`, `best_friend`, `family`, `crew`, `romance`, `enemy`, `none` |
| `lover` | `true` or `false` |
| `mutual` | `true` writes it both ways: what `a` is to `b`, and `b` to `a` |

A relation only changes the starting point. What happens in play moves it on from there.

## What a pack cannot change

The story comes first. The mod checks every pack before it writes anything, and **if one part is
refused, nothing is loaded**. The answer lists every refused part and why. A pack is refused when it:

- **changes something the story already says**: how well a story character knows you, how they
  feel about you, or what two story characters are to each other. Judy and Panam already have that
  from the game, so leave their relations with you out. A pack is for what the story does not
  cover.
- **gives someone a past with you before they have met you in the story.** Load it after you
  meet them.
- **names a stranger you have not kept.** Keep them first ([how](03a-people.md)).
- **names an id nobody has.** Check the spelling.
- **has a promise that is already overdue.** The game would close it the moment it loads, so give
  it a `due` that is still ahead.

## Finding someone's id

With the game running, open this in your browser:

```
http://127.0.0.1:8477/api/npcs
```

Find the person's name. The `npcId` beside it is their id. Named characters have short ids
(`wilson`, `judy`, `viktorvektor`); people you kept have longer ones.

## Loading a pack

There is no button for this yet. You send the file to the mod from **PowerShell** while your save
is loaded and you are in the game, not in a menu or on a loading screen.

Open PowerShell in the folder with your pack, then:

**1. Check it.** This writes nothing, and answers with anything that would be refused:

```powershell
Invoke-RestMethod -Method Post -Uri http://127.0.0.1:8477/api/packs/check -Headers @{ 'X-NCN' = '1' } -ContentType 'application/json' -InFile wilson-nekomata.json
```

`refused` empty means it is good to load.

**2. Load it:**

```powershell
Invoke-RestMethod -Method Post -Uri http://127.0.0.1:8477/api/packs -Headers @{ 'X-NCN' = '1' } -ContentType 'application/json' -InFile wilson-nekomata.json
```

The answer counts what went in, for example `memories: 1, lines: 2, promises: 1`.

If the answer says the quest facts are not read yet, or that gameplay is not live, wait a few
seconds after the load screen and try again.

**3. Save your game.** A pack becomes part of the save you are playing, like anything else that
happened. Load an older save and it was never there.

Loading a pack with the same `id` again replaces the old copy, so you can fix a pack and load it
again.

## Seeing and removing packs

The packs in the save you are playing:

```powershell
Invoke-RestMethod -Uri http://127.0.0.1:8477/api/packs
```

Remove one, by its `id`:

```powershell
Invoke-RestMethod -Method Delete -Uri http://127.0.0.1:8477/api/packs/wilson-nekomata -Headers @{ 'X-NCN' = '1' }
```

This takes out everything the pack added and puts back any relation it changed. Some things are
left alone because play has already moved past them:

- **Lines already forgotten.** People who barely know you forget dated everyday talk after about a
  week. The answer counts these as `gone`.
- **A promise you already kept or broke.** That is what happened, so it stays.
- **A relation the story has since changed.** The story's answer stays.

## Tips

- **Put what should last in `memories`.** Someone who barely knows you forgets a dated line after
  about a week (an acquaintance after a month). A memory stays, and so does a line marked
  `"long ago"`. Anyone `familiar` with you or closer keeps every line, so a relation in the same
  pack that sets `familiarity` to `familiar` or above keeps that person's lines too.
- **Write memories as them.** "I lent V the money", not "Wilson lent V the money".
- **Keep it short.** A few strong memories work better than twenty small ones.
- **Check before you load.** The check costs nothing and shows every problem at once.
