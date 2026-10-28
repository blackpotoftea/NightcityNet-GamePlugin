# The control panel

A web page the mod serves while the game runs. Open it in any browser on the same PC, for example
on a second monitor.

```
http://127.0.0.1:8477/
```

It only works while the game is running.

The first time, a **Welcome to Night City** screen covers it until your keys are set
([Setup and keys](02-setup.md)). The **SETUP** button in the left rail brings that screen back.

## The tabs

| Tab | What it is for |
|---|---|
| **Status** | Whether the mod is connected and the game is running, plus a live log of what is happening |
| **Map** | Night City, with the people and places the mod knows about |
| **NPCs** | Every character the mod knows: the cast, the people you kept, and who is around you |
| **Promoted NPCs** | The strangers you kept: who they are, where they live and work |
| **Voices** | Who has their own voice, and who still speaks in a stock voice |
| **Settings** | Every setting the mod has, saved as you change it ([where](#where-your-settings-are-kept)). The **request overrides** boxes are explained in [Request overrides](06a-request-overrides.md) |
| **Wiki ↗** | Opens this wiki in its own window |

The other tabs (World State, AI, Debug, Vision, Prompts) are for looking under the hood.

## Where your settings are kept

The mod ships its defaults in `data\config.defaults.json` inside the mod folder. **Do not edit that
file**: the next update replaces it, and nothing you put there survives.

Everything you change, your API keys included, goes into one file of your own:

```
r6\config\nightcitynet\config.user.json
```

- **By hand:** under your Cyberpunk 2077 folder, beside `Cyberpunk2077.exe`.
- **Mod Organizer 2:** in MO2's **Overwrite** folder (right-click **Overwrite** at the bottom of the
  mod list, **Open in Explorer**), under `r6\config\nightcitynet\`.

The file holds only what you changed, so it is short, and a setting you never touched follows the
mod's default, including when an update changes that default. The file is outside the mod folder, so
an update, a reinstall, or deleting the mod folder never touches it, and your keys and settings are
there when the new version starts.

- **Back it up:** copy that one file.
- **Move to another PC:** put the file in the same place there.
- **Reset one setting to the default:** remove it from the file, or delete the whole file to reset
  everything. The game must be closed. The file is made again the next time you change a setting.
- **Editing it by hand** works too, while the game is closed. It is JSON; if it does not parse, the
  Settings tab shows **Your file could not be read** and the mod runs on the defaults until you fix
  or delete it.

When a version renames or drops a setting you had changed, your value is carried over if the mod
knows the new name. Anything it does not read any more is kept in your file and listed on the
Settings tab under **In your file, not read by this version**, with its value, so nothing is lost
silently. You can delete those lines or leave them.

## Do not keep many panel tabs open

Your browser allows only six connections to one site, and each open panel tab keeps one of them.
Open six and the panel stops answering, as if the mod had died. Keep one panel tab open, and close
the old ones. The wiki window does not count toward the six.
