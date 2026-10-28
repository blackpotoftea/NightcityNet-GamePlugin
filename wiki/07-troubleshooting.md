# Troubleshooting

## Something went wrong, but the game is still running

Open the panel, go to **Debug → Report** and press **Generate zipped report**. You get the same zip as the crash report
below, saved by your browser: NightCityNet's logs, the framework logs, and any game crash reports from the last
7 days. Your API keys and your Windows user folder are taken out before it is written. If even one key would
have stayed in, no zip is written and the pane says which file it was in.

Tick **Include conversations** only when the problem is something an NPC said: that adds every prompt and reply.

## After a crash

If the game starts again, the easiest way is the panel: **Debug → Report** lists every crash at the top, with the
NightCityNet version that was running, and **Zip** next to a crash saves a zip of that crash alone with its logs.
A crash marked *older than installed* happened on an earlier version and may already be fixed.

If the game will not start, run **`NightCityNet-CrashReport.bat`**. It is in the `NightCityNet\` folder: under your Cyberpunk
2077 folder, or at the top of the NightCityNet mod folder in MO2 (right-click the mod, **Open in
Explorer**).

It writes one zip to your Desktop with:

- NightCityNet's logs
- the RED4ext, CET, redscript, ArchiveXL, TweakXL and Codeware logs
- the game's own crash reports

Your API keys are removed first, and so is your Windows user folder in the logs. Attach the zip to your bug report. The
crash dump inside is a snapshot of the game's memory, so send it to the NightCityNet developers
directly rather than posting it in public.

## Where the logs are

| Log | What |
|---|---|
| `nightcitynet-lua.log` | The scripts: what the mod did in game |
| `nightcitynet-brain.log` | The DLL: the AI, voices, memory |
| `nightcitynet.log` (beside `init.lua`) | Script errors, written by CET |

The first two are in `bin\x64\plugins\cyber_engine_tweaks\mods\nightcitynet\data\`, and
`nightcitynet.log` is one folder up. **Under Mod Organizer 2 they land in MO2's overwrite folder
instead** (in MO2, right-click **Overwrite** at the bottom of the mod list and pick **Open in
Explorer**), and any copy in the mod folder is old.

## Cache files

NightCityNet reads the game's archives directly, for clothes, bodies and voice lines. What it learns
is saved so the next launch does not have to read everything again:

| File | What |
|---|---|
| `redfs_paths.cache` | The names of the files inside the game's archives |
| `redfs_meshes.cache` | The sizes of 3D models it has already measured |

Both sit beside the logs: in `bin\x64\plugins\cyber_engine_tweaks\mods\nightcitynet\data\`, or in
MO2's overwrite folder under Mod Organizer 2. What the mod does with them is written to
`nightcitynet-redfs.log` in the same folder.

- **The first launch, and the first launch after you add mods, reads every new archive** in the
  background. That can take a few minutes. The game stays playable, but outfit and voice
  features may not find everything until it finishes.
- **The model cache clears itself** when your installed archives change. Nothing for you to do.
- **You can delete either file** while the game is closed. It is rebuilt on the next launch. Try
  this if the mod cannot find a clothing item or a voice line that you know is in the game.

## Usual problems

| Problem | Fix |
|---|---|
| Nobody answers | Open the [control panel](06-control-panel.md). If the Welcome screen is up, a key is missing |
| `print(Game.NCN_StartTurn ~= nil)` says `false` | RED4ext did not load the mod. Check `red4ext\logs\` |
| Changes did nothing after a CET reload | Quit and start the game again. A CET reload does not reload this mod |
| The panel stopped loading, but the game is fine | Too many panel tabs open. Close all but one ([why](06-control-panel.md#do-not-keep-many-panel-tabs-open)) |
| A character speaks in the wrong voice | Their own voice is made the first time you talk to them. Check the panel's **Voices** tab |
| The mic key says speech-to-text is off | Pick a microphone option in [Setup and keys](02-setup.md) |
| My keys or settings are gone after an update | They live in `r6\config\nightcitynet\config.user.json`, outside the mod folder ([where](06-control-panel.md#where-your-settings-are-kept)). Under MO2, check that **Overwrite** was not emptied. Coming from before 0.2.1, look for `data\config.json.lifted` beside the mod's data: that is your old file, already copied over |
| The Settings tab says **Your file could not be read** | Your settings file is not valid JSON, so the mod is running on the defaults. Fix the file, or delete it with the game closed and set your keys again |
| The Settings tab lists settings **not read by this version** | Lines in your file this version has no use for. Nothing is wrong; delete them or leave them |
| The game stutters and you think it is NightCityNet | Turn on **Performance capture** in the panel's Settings → FEATURES and play until it happens again. **Debug → Performance Metrics → Stutters** lists each one with what ran in it; **Save** there gives you a zip to attach. Nothing is written to disk until you press Save |
| The game crashes while a local model downloads (Pocket TTS, local speech-to-text) | Turn off ReShade. With ReShade loaded, these downloads can crash the game |
