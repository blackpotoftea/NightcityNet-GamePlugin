# Named characters, strangers, and keeping someone

Everyone in Night City can talk to you, but not everyone is the same kind of person to the mod.
There are three kinds:

| | Named characters | Strangers | Kept strangers |
|---|---|---|---|
| **Who** | People from the story: Judy, Panam, Rogue, Misty, and the smaller parts too, like bouncers, fixers and shop owners | Anyone else in the street: passers-by, bar regulars, vendors, gangers | A stranger you chose to keep |
| **Name** | Their own | The name the game gives them | Their own, for good |
| **Personality** | Written for them | Made up when you start talking to them | Made up once, then theirs for good |
| **Remembers you** | Always | Not reliably, see below | Always |
| **Saved with your game** | Yes | No | Yes |
| **Can follow you** | Yes | Yes, and that keeps them | Yes |

## Named characters

The mod recognises about 400 characters from the game's own files. They are always the same
person, wherever you meet them, so they always know who you are and what you did with them.

You never need to keep a named character. They already are kept.

## Strangers

The game makes up the crowd as you walk, and makes it up again when you load a save. The same face
on the same corner may be somebody else next time. So a stranger is a person **for now**:

- When you start talking to someone, they get the game's name for them and a personality of their
  own. So does everyone standing nearby, since they hear you and may join in.
- If you answer before the personality is ready, there is a short pause while it is written.
- After you load a save, the crowd is new people. Don't count on a stranger remembering you.

To make a stranger last, keep them.

## Keeping someone

A kept stranger keeps their face, their name, their personality and their memory of you. They get a
voice of their own, other NPCs treat them as a person, and they are saved with your game.

There are two ways to keep someone, and the difference is where they live afterwards.

### Keep in place

For someone who belongs where they are: a bartender, a vendor, a regular at their spot.

Look at them, open the debug window (**ToggleDebug**), and in **NPC target and party** press
**Keep in place**.

They stay where the game put them, on their own schedule, doing what they were doing. The game
sometimes changes a stranger's face when you come back; the mod puts the kept face back.

### Take them along

For someone you want with you. Ask them to follow you ("come with me"), or press **Promote** in the
same place in the debug window.

The game will not let its own crowd leave their spot, so the mod makes a body of its own that looks
the same and walks with you. It comes back when you load the save.

A stranger is also kept automatically when they put you in touch with somebody they know, or when
you reach them by phone through someone else.

### When it is refused

Some people cannot be taken along:

- **Someone the current quest needs.** Taking them away could break the quest.
- **Someone the mod has not finished recognising.** This takes a moment after they appear. Try again.

### Letting someone go

When someone you took along is in front of you, the debug window shows **Let her go** instead of the
keep buttons. The mod's body of them goes away and is no longer brought back on load. They keep
their name and their memory of you.

## Where to find them

The control panel lists everyone:

- **NPCs** shows named characters and kept strangers in one list. **SUMMON** puts one of them in front
  of you, and **UNSUMMON** removes that body again.
- **Promoted NPCs** is where you see and change a kept stranger's details: who they are, where they
  live and where they work.

See [The control panel](06-control-panel.md) and [Memory](04-memory.md).
