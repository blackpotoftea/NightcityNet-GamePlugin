# Development

For modders and the curious: an AI agent such as Claude Code can reach into your running game through
the mod. It can make someone phone or text V, run Lua inside the game and read back the answer, list the
mod's own functions with what each one does, load and make saves, and read how much frame time the mod
costs.

This is the **MCP endpoint**. MCP (Model Context Protocol) is the standard way an AI agent is given
tools. The mod serves it from the same place as the [control panel](06-control-panel.md):

```
http://127.0.0.1:8477/mcp
```

It only answers while the game is running.

## Connect Claude Code

Run this once, in a terminal:

```
claude mcp add --transport http ncn http://127.0.0.1:8477/mcp --header "X-NCN: 1"
```

- The `X-NCN: 1` header is required. Without it the mod refuses the request.
- `claude mcp list` shows `ncn` as connected while the game is running. With the game closed it shows
  as failed, which is expected.
- To remove it: `claude mcp remove ncn`.

Any other MCP client works the same way: an **HTTP** server at that address, with the header
`X-NCN: 1` on every request.

If you changed the panel's port in **Settings** (`web.port`, which takes effect after restarting the
game), use that port instead of 8477. If you
set a panel password (`web.token`), add a second header: `--header "X-NCN-Token: <your token>"`.

## The tools

The agent sees every tool below as soon as it connects, each with a description of what it does and
what it takes, so you never have to tell it any of this.

**The phone**

| Tool | What it does |
|---|---|
| `contacts` | Who is in V's phone, the id to use for each of them, and whether they can be called and texted right now |
| `phone_call` | Someone phones V. Give `who` (an id from `contacts`) and, if you like, `about`: they talk about it in their own words once V picks up |
| `phone_dial` | V phones someone. They pick up after a few rings and answer; V replies with the talk key or the mic |
| `hang_up` | Ends the call, including one that is still ringing |
| `phone_text` | Someone texts V. Give `text` for those exact words, or `about` to have them write it themselves |

**Saves and the game**

| Tool | What it does |
|---|---|
| `menu_state` | Whether you are in the main menu, loading, or in the game. Works from the main menu too |
| `save_list` | Your saves, newest first |
| `save_request` | Loads, makes or deletes a save, goes back to the main menu, or quits the game |

**For modders**

| Tool | What it does |
|---|---|
| `lua_eval` | Runs a piece of Lua inside the game, the same as typing it into the Cyber Engine Tweaks console, and returns the answer |
| `natives` | Lists the mod's own functions (all named `NCN_...`) with what they take and return, and what they do where that is written down, so the agent knows what it can call. `{filter: "Weather"}` narrows the list |
| `perf` | The mod's frame cost, the same numbers as the control panel's **Debug → Perf** view. With `{on: true, reset: true}` it starts a fresh measurement |

You do not call these yourself. You ask the agent in plain words, and it calls them. For example:

- "Have Panam call me and ask if I want a large pepperoni pizza." The agent calls `phone_call` with
  `who: panam` and that as `about`; your phone rings.
- "Who can I call right now?" The agent calls `contacts` and reads you the list.
- "Load my newest save." The agent calls `save_list`, then `save_request` with that save.
- "Run `1+1` in the game." The agent calls `lua_eval` and gets `2`.
- "Measure the mod's frame cost while I drive for a minute." The agent starts `perf`, waits, then
  reads it.
- "What can the mod tell you about the weather?" The agent calls `natives` with a filter, then runs
  the one it needs through `lua_eval`.

`contacts` checks every person in the phone in one go, so the game can stutter for a moment (about
0.05 s) when it runs. The other phone tools are instant.

## What `lua_eval` gives back

- An expression gives its value: `1+1` returns `2`.
- Statements need a `return`: `local p = GetPlayer() return p:GetWorldPosition()`.
- Anything the code prints comes back too.
- Tables come back written out, up to 64 KB. A very large one is cut off rather than slowing the game.
- An error comes back as an error, with its message.

Some Cyber Engine Tweaks helpers, such as `GameOptions.List`, write to CET's own console instead of
returning anything, so nothing comes back from them. Use the version that returns a value, such as
`GameOptions.Get`.

## When it answers something else

| Answer | What it means |
|---|---|
| `not running: gameplay is not live` | You are in the main menu or a loading screen. Load into the game first. `menu_state`, `save_list`, `save_request` and `natives` work there anyway |
| `a call is already up -- hang_up first` | One phone call at a time. `hang_up`, then try again |
| `"<id>" cannot be called` | That id is not in the phone, or the story has them dead or away. `contacts` says who can be called |
| `Lua did not answer` | The game is still starting, or a save is loading. Try again in a moment |
| `busy` | Another call is still running. Calls go one at a time |
| The request is refused (403) | The `X-NCN: 1` header is missing |
| Nothing answers at all | The game is not running, or the port is different (see above) |

## Be careful

`lua_eval` runs **any** Lua the agent writes, inside your game. It can change your save, spawn or
delete things, and crash the game. `save_request` can delete a save for good.

- Only connect an agent you trust, and read what it plans to run when it matters.
- Save before letting an agent experiment.
- The endpoint answers this PC only (`127.0.0.1`). Do not change the panel's address to make it
  reachable from other machines.
