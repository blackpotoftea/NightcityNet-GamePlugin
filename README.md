# NightCityNet

An LLM-driven NPC brain for Cyberpunk 2077: NPCs who remember what you said, know where they are,
and answer in a voice of their own — cloned from their lines in your game, if you say you have
permission.

## Features

- **Talk to anyone.** Look at someone and type or speak (hold-to-talk mic). They answer out loud,
  with subtitles, in their own words. Ask for something and they may agree, refuse, bargain or ask
  for money.
- **About 400 named characters** from the game's own files — Judy, Panam, Rogue, Misty, and the
  bouncers, fixers and shop owners too — always themselves, wherever you meet them.
- **Strangers are people.** Anyone in the street gets a name, a job, a mood and a personality the
  moment you talk to them. Bystanders hear you and may join in.
- **Keep a stranger.** Promote someone and they keep their face, name, personality, voice and memory
  of you, saved with your game. Keep them where they live, or take them along.
- **They remember.** Conversations, texts, calls, and money you paid or refused — per save, so an
  older save remembers only what had happened by then. Write someone a past with you in a memory
  pack.
- **Voices of their own.** Each named character's voice is cloned from their own lines in your game,
  if you say you have permission (Inworld or ElevenLabs). Or use stock voices, or subtitles only.
- **Lip sync and expressions** on NPC faces while they speak.
- **Phone.** Text your contacts and they reply in the thread; call them, or they call you, and talk
  with the same keys. They know about the texts the story sent you.
- **Your words for the game's choices.** When the game shows its dialogue list, say a choice in your
  own words and V's line plays as if you picked it.
- **Johnny Silverhand.** After Playing for Time, call him by name. He knows V's journal and jobs, and
  how he feels about you follows your story choices.
- **Companions.** "Follow me", "wait here", "get in the car". Pay someone, get paid, buy things, arm a
  follower and hand them items through the Gear screen.
- **Control panel** in your browser beside the game: setup, settings, every NPC and their memory,
  summon anyone in front of you, a player wiki, and a one-click bug report.
- **Cheap or free.** About 10–20 cents an hour of play on the default model through OpenRouter, or
  free with a local model (Ollama, LM Studio).
- **Optional, 18+:** intimate scenes with [PoNC](https://www.nexusmods.com/cyberpunk2077/mods/22962)
  animations, and body sound from a sound pack you own.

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

The full guide — settings, sound packs, how to pay, promote, recruit and equip NPCs — is
`NightCityNet\README.txt` inside the zip.

## Something wrong?

1. Run `NightCityNet\NightCityNet-CheckInstall.bat` first. It names every missing, damaged or
   left-over file and writes `NightCityNet\install-check.txt`.
2. After a crash, run `NightCityNet\NightCityNet-CrashReport.bat`. It writes one zip to your
   Desktop with API keys and your user folder taken out.
3. No crash but something is off: in the panel, **Debug → Report → Generate zipped report**.

Attach those to your report in [Issues](https://github.com/blackpotoftea/NightcityNet-GamePlugin/issues).
The crash dump inside the zip is a snapshot of the game's memory — send it to the developers rather
than posting it in public.

## Licence

NightCityNet is © 2026 blackpotoftea. See [LICENSE](LICENSE). Bundled third-party components keep
their own licences, shipped in `licenses\` inside the zip.

## Credits

Inspired by these mods — go and endorse them:

- [Night City Allies - Immersive Companion System](https://www.nexusmods.com/cyberpunk2077/mods/27625)
- [The Grid (Custom Street Light Hours - Weather Effects - Blackouts)](https://www.nexusmods.com/cyberpunk2077/mods/34592)
