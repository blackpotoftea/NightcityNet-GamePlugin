# Getting started

## Required mods

Install these first. Without any one of them, NightCityNet does not load.

| Mod | What it does for NightCityNet |
|---|---|
| [RED4ext](https://github.com/WopsS/RED4ext) | Loads the mod's main DLL |
| [Cyber Engine Tweaks (CET)](https://github.com/maximegmd/CyberEngineTweaks) | Runs the mod's scripts, and is where you bind its keys |
| [redscript](https://github.com/jac3km4/redscript) | Compiles the in-game UI: the text box, the phone, the HUD |
| [Codeware](https://github.com/psiberx/cp2077-codeware) | UI library the mod's screens are built on |
| [ArchiveXL](https://github.com/psiberx/cp2077-archive-xl) | Loads the mod's archives |
| [TweakXL](https://github.com/psiberx/cp2077-tweak-xl) | Applies the mod's game tweaks |
| [Boneware v0.1.3](https://github.com/Mozz3d/Boneware/releases/tag/v0.1.3) | Moves NPC faces: lip sync and expressions. Without it the mod's scripts do not compile |

**Optional:** [Input Loader](https://github.com/jackhumbert/cyberpunk2077-input-loader), for default
key bindings and smoother hold-to-talk.

## Installing

- **Mod Organizer 2 or Vortex:** install the zip as a mod. It is already laid out like the game folder,
  so there is nothing to repack.
- **By hand:** extract the zip into your Cyberpunk 2077 folder, so that `bin\`, `r6\`, `archive\` and
  `red4ext\` land beside `Cyberpunk2077.exe`.

## Updating

Install the new zip the same way: replace the mod in MO2 or Vortex, or extract over your game
folder. Your keys and settings are not in the mod folder, so they stay
([where they are](06-control-panel.md#where-your-settings-are-kept)). Then start the game fresh.

Coming from a version before 0.2.1, your old `data\config.json` is picked up on the first start,
your keys and changed settings are copied into the new file, and the old file is renamed
`config.json.lifted`. You can delete it once the mod runs.

## First launch

1. **Start the game.** If the game was already running, quit and start it again. A CET reload is not
   enough, because the game only reads the mod's scripts and archives at startup.
2. **Check that it loaded.** Press the CET overlay key (the one you picked when CET first started),
   open **Console**, and type:

   ```
   print(Game.NCN_StartTurn ~= nil)
   ```

   `true` means the mod is running. `false` means RED4ext did not load it. Look in `red4ext\logs\`.
3. **Bind your keys** in CET's **Bindings** tab. See [Talking to NPCs](03-talking.md#keys).
4. **Set up your keys.** Nobody talks until you do. [Setup and keys](02-setup.md) walks through it,
   including what an API key is.
