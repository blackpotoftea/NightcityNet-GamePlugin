# AGENTS.md

For an AI agent (Claude Code, Codex, Cursor, …) helping a player or a modder with NightCityNet: how
to reach the running game over MCP, where the logs are, and how to get a bug or crash report.

This repository is the **released mod, unpacked** — the contents of the game 2.5 zip, laid out like
the game folder. It is not the source code. The zips themselves (game 2.5, game 2.31, sound-pack
adapters) are on the [Releases](https://github.com/blackpotoftea/NightcityNet-GamePlugin/releases)
page. Player docs are in [`wiki/`](wiki/index.md).

## What is where

| Path | What |
|---|---|
| `red4ext/plugins/nightcitynet/` | The brain: `NightCityNet.dll` and its runtimes; `stt/` is speech-to-text |
| `bin/x64/plugins/cyber_engine_tweaks/mods/nightcitynet/` | The CET Lua bridge (`init.lua` and folders by domain) |
| `…/nightcitynet/data/` | Shipped data: `config.defaults.json` (every setting and its default), `characters/` (one `.prompt` per character), `templates/` (the prompts), `routines/`, `story/`, `world_state.json`, `wiki/` |
| `r6/scripts/nightcitynet/` | redscript UI |
| `r6/tweaks/` | TweakXL yaml |
| `archive/pc/mod/` | ArchiveXL archives |
| `NightCityNet/` | Player tools: `NightCityNet-CheckInstall.bat`, `NightCityNet-CrashReport.bat`, the install manifest, `README.txt` |
| `licenses/` | NightCityNet's licence and every bundled third party's |

**The player's own settings are not in the mod folder.** Keys and every changed setting live in
`r6\config\nightcitynet\config.user.json` (under Mod Organizer 2: MO2's `overwrite\` folder). Never
edit `config.defaults.json` — the next update replaces it. Never paste, print or commit an API key
from `config.user.json`.

## MCP: talk to the running game

The mod serves an MCP endpoint while the game runs, on the same port as the control panel:

```
http://127.0.0.1:8477/mcp
```

Connect Claude Code once:

```
claude mcp add --transport http ncn http://127.0.0.1:8477/mcp --header "X-NCN: 1"
```

- **`X-NCN: 1` is required** on every request; without it the mod answers 403.
- If the player set a panel password (`web.token`), add `--header "X-NCN-Token: <token>"`.
- If they changed `web.port`, use that port.
- `claude mcp list` shows `ncn` failed while the game is closed. That is expected.
- Any other client: an **HTTP** MCP server at that address, the same header.

The server describes its own tools on connect (`tools/list`). The main ones:

| Tool | What it does |
|---|---|
| `menu_state` | Main menu, loading, or in game. Works from the main menu |
| `save_list` / `save_request` | List saves; load, make or delete one, go to the main menu, quit |
| `contacts`, `phone_call`, `phone_dial`, `phone_text`, `hang_up` | Make someone call or text V, or V call them |
| `lua_eval` | Run Lua inside the game (as the CET console) and get the value back. Statements need a `return` |
| `natives` | The mod's own `NCN_*` functions with what each does. `{filter: "Weather"}` narrows it |
| `perf` | The mod's frame cost. `{on: true, reset: true}` starts a fresh measurement |
| `inspect_npc` | A picture of an NPC from the mod's own off-screen camera |

Answers you will see: `not running: gameplay is not live` (load into the game first), `Lua did not
answer` (still starting or loading — retry), `busy` (one call at a time). Full reference:
[`wiki/09-development.md`](wiki/09-development.md).

**`lua_eval` runs anything, in the player's game.** It can change their save, spawn or delete things
and crash the game, and `save_request` can delete a save for good. Say what you will run before you
run it, and have the player save first.

## Logs

| Log | Where | What |
|---|---|---|
| `nightcitynet-brain.log` | `bin\x64\plugins\cyber_engine_tweaks\mods\nightcitynet\data\` | The DLL: AI, voices, memory |
| `nightcitynet-lua.log` | same folder | The Lua bridge: what the mod did in game |
| `nightcitynet-redfs.log` | same folder | Reading the game's archives (clothes, bodies, voice lines) |
| `nightcitynet.log` | `…\mods\nightcitynet\` (beside `init.lua`) | Lua errors, written by CET |
| RED4ext | `red4ext\logs\` | Whether the DLL loaded at all |
| redscript | `r6\logs\redscript_rCURRENT.log` | Script compile errors; one error drops a whole file |

**Under Mod Organizer 2 every one of these is in MO2's `overwrite\` folder**, at the same relative
path, and any copy in the mod folder is stale. Read the overwrite copy.

First check when "nothing works": in the CET console, `print(Game.NCN_StartTurn ~= nil)`. `false`
means RED4ext did not load the DLL — read `red4ext\logs\`.

## Reports

All of these mask API keys and the Windows user folder before anything is written. If a key would
survive, no zip is written.

| When | How | Result |
|---|---|---|
| Is the install right? | Run `NightCityNet\NightCityNet-CheckInstall.bat` | `NightCityNet\install-check.txt`: missing, damaged or left-over files, and what RED4ext said when it loaded the DLL. Never deletes anything. Live copy from a running game: `GET /api/install` |
| Something is wrong, game still running | Panel: **Debug → Report → Generate zipped report**. Tick **Include conversations** only when the problem is what an NPC said | A zip in the browser's downloads |
| The same, without the browser | `curl -X POST http://127.0.0.1:8477/api/report -H "X-NCN: 1" -H "Content-Type: application/json" -d "{}" -o ncn-report.zip` — `{"conversations": true}` adds every prompt and reply. `GET /api/report/plan` lists what would go in | `ncn-report.zip` |
| After a crash, the game starts again | Panel: **Debug → Report** lists every crash with the version that ran; **Zip** beside one saves that crash with its logs | A zip of that crash |
| After a crash, the game will not start | Run `NightCityNet\NightCityNet-CrashReport.bat` (in MO2: right-click the mod → Open in Explorer) | A zip on the Desktop: our logs, the RED4ext, CET, redscript, ArchiveXL, TweakXL and Codeware logs, the game's crash reports |
| Stutters | Panel Settings → FEATURES → **Performance capture** on, play until it happens; **Debug → Performance Metrics → Stutters → Save** | A zip with each stutter and what ran in it |

**A crash zip holds a memory dump of the game.** Send it to the NightCityNet developers directly; never
attach it to a public issue. Logs and `install-check.txt` are fine to post.

## Ground rules

- A full game restart after any change to the mod's files. A CET reload does not reload this mod.
- Check the player's game version first: a `-game2.5` build does not load on 2.31, nor the reverse.
  Requirements per version are in the [README](README.md#requirements).
- Never change the panel's address (`web.bind`) to reach the game from another machine.
