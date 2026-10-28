# NightCityNet

An LLM-driven NPC brain for Cyberpunk 2077: NPCs who remember what you said, know where they are,
and answer in a voice of their own — cloned from their lines in your game, if you say you have
permission.

## Features

### Talk to anyone

- **Look at someone and say something.** Type it, or hold the mic key and speak. They answer out
  loud, in their own words, with subtitles or a speech bubble over their head. A small dot shows who
  will answer.
- **They decide for themselves.** Ask for something and they may agree, refuse, bargain or ask for
  money. Nothing is scripted: no dialogue trees, no canned lines.
- **Your words for the game's own choices.** When the game shows its dialogue list, say what V means
  in your own words and the matching choice plays, as if you had picked it. A question of your own
  goes to the person instead.
- **Conversations end naturally** when one of you walks away, the talk goes quiet, you sleep, or the
  call hangs up — and the NPC files away what happened.

### People, not props

- **About 400 named characters** recognised from the game's own files — Judy, Panam, Rogue, Misty,
  and the bouncers, fixers and shop owners too. Each is always the same person, wherever you meet
  them.
- **The crowd is alive.** Anyone in the street gets a name, a job, a mood and a personality the
  moment you talk to them. Bystanders hear you too, and may join in.
- **Keep a stranger.** The game re-rolls its crowd; promote someone and they keep their face, name,
  personality, voice and memory of you, saved with your game. Leave them at their bar or their stall
  on their own schedule, or take them along with you.
- **They know where they are.** The district, the place, the time of day, the weather, who else is
  around and what V is wearing and carrying — and who gave V which job, with V's next step in it.
- **Johnny Silverhand.** After *Playing for Time*, call him by name and he appears beside you. He
  knows V's journal, rode along on everything V did, and how he feels about you follows your story
  choices, not your small talk.

### The city talks back on its own

- **People speak up unasked.** A game master watches what is going on around V and now and then lets
  someone act without being spoken to — a comment, a reaction, a word to the person beside them.
- **NPCs talk to each other**, in the room or down the phone, and answer each other back and forth.
- **They react to what they see.** A fight, a death, a crime: whoever witnessed it remembers it, and
  only they do.
- **Eyes and heads turn** to whoever is speaking, or to V.
- **Personal space.** Stand too close to a cop or a ganger and you get a warning before it turns into
  a fight.
- **Hold-ups.** Point a gun at a civilian and they hand over their cash, run once you are done, and
  call the police.
- **News on the TVs.** Police calls, severe weather and the gigs a reporter would cover become N54
  stories, read in the anchor's voice on the screens near V, with breaking news cutting in.
- **Weather** of our own, with the sky to match.

### Memory

- **They remember you** — conversations, texts, calls, promises, money paid or refused — and bring
  up what matters next time.
- **Promises come due.** Agree to meet someone later and it is kept on the game clock; they hold you
  to it.
- **Memory belongs to your save**, like your inventory: load an older save and NPCs remember only
  what had happened by then. Two playthroughs never share memories.
- **Memory packs** let you write someone a past with you, from a file.

### Voices and faces

- **Voices of their own.** If you say you have permission, each named character's voice is cloned
  from their own lines in your game the first time you talk to them — V's too (Inworld or
  ElevenLabs). Otherwise stock voices, or subtitles only.
- **Lip sync and facial expressions** on NPC faces as they speak.

### Phone

- **Text your contacts** and they reply in the thread, written for them at the time.
- **Call them, or they call you**, and talk with the same keys as face to face.
- **They reach out.** People who have not heard from V in a while text or call now and then.
- **They sleep.** A text at 3 a.m. waits for their morning and a call rings out; once up, they get
  back to you.
- **They know the story's texts.** A fixer who texted you about a job knows they did.

### Companions

- **"Follow me", "wait here", "you can go", "get in", "get out".** Followers keep pace at your
  shoulder, keep their distance in tight rooms and in fights, and stand beside you while you talk.
- **They get back up.** A companion who goes down in a fight stays down for a while, then stands up.
- **They come back after a load** and through fast travel.
- **Money changes hands.** Pay someone, get paid, buy what they sell — a card on screen asks you to
  confirm, and they remember whether you paid.
- **Gear.** Arm a follower with your weapons and hand them items; what they carry stays through
  saves.

### Control panel and cost

- **A control panel in your browser** beside the game: setup, every setting, every NPC and what they
  remember, summon anyone in front of you, the player wiki, and a one-click bug report.
- **Cheap or free.** About 10–20 cents an hour of play on the default model through OpenRouter
  ($5 buys 25–50 hours), or free on a local model (Ollama, LM Studio).
- **Turn anything off.** The big features each have a switch in the panel's Settings.

### Optional, 18+

- **Intimate scenes** with [PoNC](https://www.nexusmods.com/cyberpunk2077/mods/22962) animations,
  consent first, and body sound from a sound pack you own. Off for stream-safe play.

## Download

Get the latest build from **[Releases](https://github.com/blackpotoftea/NightcityNet-GamePlugin/releases/latest)**.

This repository holds the unpacked contents of the game 2.5 zip, so you can browse the shipped
templates, characters and other data without downloading anything. Each release attaches the zips
themselves; pick the one whose name matches your game:

| Zip | Game version |
|---|---|
| `NightCityNet-<version>-game2.31.zip` | Cyberpunk 2077 2.31 |
| `NightCityNet-<version>-game2.5.zip` | Cyberpunk 2077 2.5 |
| `NightCityNet-<pack>-adapter-<version>.zip` | Optional — maps a sound pack you own (see the README in the zip) |

## Requirements

Install these first, at the versions for your game. **Without Boneware nothing of ours loads**, and
it is not on Nexus.

| Mod | Game 2.5 | Game 2.31 | Why |
|---|---|---|---|
| [RED4ext](https://www.nexusmods.com/cyberpunk2077/mods/2380) | 1.31.0 | 1.30.0 | loads the brain DLL |
| [Cyber Engine Tweaks (CET)](https://www.nexusmods.com/cyberpunk2077/mods/107) | 1.38.1 | 1.37.1 (Scripting fixes) | the Lua bridge |
| [redscript](https://www.nexusmods.com/cyberpunk2077/mods/1511) | 0.5.32 | 0.5.32 | compiles our scripts |
| [Codeware](https://www.nexusmods.com/cyberpunk2077/mods/7780) | 1.21.1 | 1.20.6 | the UI |
| [ArchiveXL](https://www.nexusmods.com/cyberpunk2077/mods/4198) | 1.28.1 | 1.27.5 | mounts our archives |
| [TweakXL](https://www.nexusmods.com/cyberpunk2077/mods/4197) | 1.12.0 | 1.11.5 | applies our tweaks |
| Boneware — NPC faces and lip sync | [unofficial 2.5 build ef91fad](https://github.com/user-attachments/files/33927164/Boneware-patch-2.5-ef91fad.zip) (the author is still working on it) | [exactly v0.1.3](https://github.com/Mozz3d/Boneware/releases/tag/v0.1.3) | drives NPC faces |

Optional: [Input Loader](https://github.com/jackhumbert/cyberpunk2077-input-loader) for default key
bindings and clean hold-to-talk.

## Install

- **Manual:** extract the zip into your Cyberpunk 2077 folder, so `bin\`, `r6\`, `archive\` and
  `red4ext\` land beside `Cyberpunk2077.exe`.
- **MO2 / Vortex:** install the zip as a mod. It is already in game-root layout.

Then start the game (a full restart, not a CET reload) and open the control panel at
<http://127.0.0.1:8477/>. A fresh install opens on the setup screen: an API key for the AI
(OpenRouter by default, or a local model with no key), a voice service (or none), and an optional
microphone.

The full guide is the **[wiki](wiki/index.md)**:
setup and keys with screenshots, what it costs, talking, keeping people, Johnny, memory, the phone,
the control panel, troubleshooting and the FAQ. The same pages are in the control panel's **Wiki**
window, and `NightCityNet\README.txt` inside the zip covers settings, sound packs and the how-to.

## Something wrong?

1. Run `NightCityNet\NightCityNet-CheckInstall.bat` first. It names every missing, damaged or
   left-over file and writes `NightCityNet\install-check.txt`.
2. After a crash, run `NightCityNet\NightCityNet-CrashReport.bat`. It writes one zip to your
   Desktop with API keys and your user folder taken out.
3. No crash but something is off: in the panel, **Debug → Report → Generate zipped report**.

Attach those to your report in [Issues](https://github.com/blackpotoftea/NightcityNet-GamePlugin/issues).
The crash dump inside the zip is a snapshot of the game's memory — send it to the developers rather
than posting it in public.

Using an AI agent to help? Point it at **[AGENTS.md](AGENTS.md)**: connecting it to your running game
over MCP, where every log is, and how to make each report.

## Licence

NightCityNet is © 2026 blackpotoftea. See [LICENSE](LICENSE). Bundled third-party components keep
their own licences, shipped in `licenses\` inside the zip.

## Credits

Inspired by these mods — go and endorse them:

- [Night City Allies - Immersive Companion System](https://www.nexusmods.com/cyberpunk2077/mods/27625)
- [The Grid (Custom Street Light Hours - Weather Effects - Blackouts)](https://www.nexusmods.com/cyberpunk2077/mods/34592)
