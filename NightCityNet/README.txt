NightCityNet 0.2.2, for Cyberpunk 2077 2.5
=======================================================================

This build runs on game version 2.5 only. Another game version needs
the NightCityNet zip with that version in its name.

An LLM-driven NPC brain for Cyberpunk 2077: NPCs who remember what you
said, know where they are, and answer in a voice of their own - cloned
from their lines in your game, if you say you have permission.


INSTALL
-----------------------------------------------------------------------
Extract this archive into your Cyberpunk 2077 folder, so that bin\,
r6\, archive\ and red4ext\ land beside Cyberpunk2077.exe.

MO2 / Vortex: install the zip as a mod. The layout is already game
root, so no repackaging is needed.


REQUIRED MODS  (install these first)
-----------------------------------------------------------------------
RED4ext      loads the brain DLL
             https://github.com/WopsS/RED4ext
CET          Cyber Engine Tweaks, the Lua bridge
             https://github.com/maximegmd/CyberEngineTweaks
redscript    compiles r6\scripts\nightcitynet\*.reds
             https://github.com/jac3km4/redscript
Codeware     the reds UI imports Codeware.UI
             https://github.com/psiberx/cp2077-codeware
ArchiveXL    mounts archive\pc\mod\*.archive.xl
             https://github.com/psiberx/cp2077-archive-xl
TweakXL      applies r6\tweaks\*.yaml
             https://github.com/psiberx/cp2077-tweak-xl
Boneware     drives NPC faces (lipsync, expressions). Get v0.1.3
             from GitHub - it is not on Nexus, and it is the one
             most people miss:
             https://github.com/Mozz3d/Boneware/releases/tag/v0.1.3

             WITHOUT BONEWARE NOTHING OF OURS LOADS: our scripts do
             not compile, and no NPC will talk.

Optional: Input Loader, for default key bindings and clean
hold-to-talk. https://github.com/jackhumbert/cyberpunk2077-input-loader


OPTIONAL MODS  (intimate scenes, 18+)
-----------------------------------------------------------------------
PoNC         Pleasures of Night City, the animations. Some scenes
             need it and are refused without it.
             https://www.nexusmods.com/cyberpunk2077/mods/22962
OSSO         Ostim Standalone Sound Overhaul, the body sounds. A
             Skyrim mod: NightCityNet only reads its audio. It needs
             the adapter, see SOUND PACKS below.
             https://www.nexusmods.com/skyrimspecialedition/mods/120663


SETUP  (in the control panel - no file to edit)
-----------------------------------------------------------------------
Start the game, then open the control panel in your browser:

  http://127.0.0.1:8477/

A fresh install opens on the setup screen, and it stays there until
the mod has what it needs. It says why each item is needed and links
where to get it:

  Text (the AI)   an API key. The default service is OpenRouter.
                  Running a local model instead (Ollama, LM Studio)?
                  Give its address and no key is needed.

  Voices          Inworld or ElevenLabs, each with its own key - or
                  None, which is a supported text-only setup.

  Microphone      optional. Off, or local speech-to-text (downloads
                  its model from the same screen, no account), and a
                  check button to test your mic.

Every other setting has a working default.


SETTINGS  (where yours live, and why an update keeps them)
-----------------------------------------------------------------------
The zip ships every setting with its default in

  bin\x64\plugins\cyber_engine_tweaks\mods\nightcitynet\data\config.defaults.json

Do not edit that file: the next update replaces it. Everything you
change - keys, model, every slider on the panel's Settings page - is
written to a second, small file that holds ONLY what you changed:

  r6\config\nightcitynet\config.user.json

In MO2 that lands in your overwrite\ folder, not in the mod, so
reinstalling the zip as Replace or Merge keeps it. Without MO2 it sits
in the game folder beside r6\scripts, and extracting a new zip over
the game never writes it. Edit it by hand if you like (the defaults
file beside it is the reference for the key names); the panel's
Settings page shows any key in it that this version no longer reads.

Updating from a version before 0.2.1? Your old data\config.json is
read once on the first start, moved into config.user.json, and
renamed config.json.lifted. Nothing to do by hand.

VOICES are made on YOUR Inworld account; none ship in this zip.
The setup asks whether you have permission to use the game's own
voice lines. Answer Yes and each named character is cloned from
their own game lines the first time you talk to them, and V the
first time V speaks - one custom voice on your account each, and
that first reply waits for it. Answer No, or leave it unanswered,
and everyone, V included, speaks in the voice service's stock
voices, and nothing is cloned. Change the answer at the top of the
panel's Voices tab.


SOUND PACKS  (optional, and no audio ships here)
-----------------------------------------------------------------------
Body sound during intimate scenes is read from a sound pack you
install yourself. NightCityNet ships none of that audio and copies
none of it - only an adapter saying how a pack's folders map to its
cues. Adapters in this build: OSSO

Two ways to point it at your pack, and you only need one:

  1. Take the matching NightCityNet-<pack>-adapter zip beside this
     one and extract it into the ROOT of that pack's own folder,
     overwriting. In MO2, install the adapter zip under the same
     name as the pack's mod and choose Merge. With
     audio.sfx_pack_roots left empty (the default), NightCityNet
     looks at the mod folders beside its own and picks up any that
     carries that file.

     Without MO2, put the pack in the game folder itself, so that
     these two exist (OSSO shown; the Skyrim-only .esp, Scripts,
     SKSE and Interface folders are not needed):

         Cyberpunk 2077\ncn_sfx_pack.json
         Cyberpunk 2077\sound\fx\OSSO\...

  2. Or set audio.sfx_pack_roots on the panel's Settings page (or
     in your config.user.json, see SETTINGS below) to the pack's
     root folder. Use this when the pack lives somewhere else.

Finding no pack is silent and is not a fault.


FIRST RUN
-----------------------------------------------------------------------
1. Start the game. A FULL restart, not a CET reload: redscript and
   archives are only read at startup.
2. In the CET console:

     print(Game.NCN_StartTurn ~= nil)

   true means the brain loaded. false means RED4ext did not load the
   plugin - check red4ext\logs\.
3. Finish the setup screen in the control panel (see SETUP).
4. Bind keys in CET's Bindings tab: TalkType to type, TalkMic to
   talk by voice (hold to speak, release to send), and ToggleDebug for
   the debug window.


HOW TO
-----------------------------------------------------------------------
Everything starts with talking. Look at someone, press TalkType, type,
and press TalkType again to send - or hold TalkMic and speak. NPCs decide for themselves, so ask in
plain words. To force something, use the NightCityNet debug window: it
shows while the CET overlay is open (ToggleDebug hides it), and its
buttons run the same actions.

MONEY
  Pay someone     Offer it in chat ("I'll give you 500 for that").
                  When they ask, a card appears on the right: Y pays,
                  N or Esc refuses, and it refuses by itself after 30
                  seconds. They remember whether you paid.
  Get paid        NPCs can hand you eddies (a cut, a reward). You get
                  the game's usual money popup.
  Buy things      Ask someone who sells it. The same card asks you to
                  confirm the price.
  By hand         Debug window -> Money (eddies) -> type an amount,
                  aim at them -> Give NPC (V pays).

PROMOTE (keep a stranger)
  Named characters (Judy, Panam...) never need it. Random people run
  on a generic profile. Promoting files them in your save: their face
  stops re-rolling, they get their own personality, and other NPCs
  treat them as a person.

  Someone who stays put (a bartender, a vendor, a regular at their
  spot): aim at them -> debug window -> NPC actions (by hand) ->
  Persist Npc. They stay where they live.

  Someone walking by: ask them to follow you. That promotes them
  automatically, and they survive saves and fast travel.

  Give the mod a minute after loading before promoting anyone.

FOLLOW
  "Follow me" or "come with me" and they join you; "you can go" and
  they leave. In a car, "get in" and "get out" work too.

  Debug window -> NPC actions (by hand): Follow, Dismiss, Wait here,
  Move to look-at, Get in car (with V), Get out.

  Wait here parks them and they stay in your party; Follow brings them
  back. Dismiss is goodbye: a promoted stranger's body disappears, but
  their memories stay.

INVENTORY
  Only for someone following you, while you are on foot and out of
  combat. Look at them, press F (interact) and pick Gear. Draw weapon
  and Stow weapon are in the same list.

  Left: their two weapon slots and what they carry. Right: your
  things, with tabs.

  Arm them        Click a slot, then one of your weapons. [ Take back ]
                  under the slot returns it.
  Give an item    Click it on your side; a stack asks how many. Click
                  it on their side to take it back.

  Equipped gear, quest items, cyberware and eddies cannot be handed
  over (use MONEY for eddies). What they carry stays through saves.
  Esc closes the screen.


NOT WORKING?
-----------------------------------------------------------------------
Run NightCityNet-CheckInstall.bat FIRST, before you report anything. It
is in the same NightCityNet\ folder as the crash report below. It checks
every file this zip installed, that the mod sits where RED4ext and CET
look for it, and what RED4ext said when it loaded our DLL. It names each
missing or damaged file, and any file in our folders that this version
never shipped (an older version's, left behind by an update copied over
the top). It never deletes anything: it tells you which files to remove
yourself. The answer is written to NightCityNet\install-check.txt --
attach it, with the crash report zip, to your report.


SOMETHING WRONG, BUT NO CRASH
-----------------------------------------------------------------------
In the panel, Debug -> Report -> Generate zipped report. The same zip as below,
saved by your browser, with the same API keys and user folder taken out.


AFTER A CRASH
-----------------------------------------------------------------------
Run NightCityNet-CrashReport.bat. It is in the NightCityNet\ folder --
under your Cyberpunk 2077 folder, or at the top of the NightCityNet mod
folder in MO2 (right-click the mod, Open in Explorer).

It writes one zip to your Desktop: NightCityNet's logs, the RED4ext,
CET, redscript, ArchiveXL, TweakXL and Codeware logs, and the game's
own crash reports. API keys and your Windows user folder are taken out
first. Attach the zip to your bug report. The crash dump inside is a
snapshot of the game's memory, so send it to the NightCityNet
developers rather than posting it in public.


LOGS
-----------------------------------------------------------------------
nightcitynet-lua.log (the bridge) and nightcitynet-brain.log (the
brain) are written to the mod's data folder, and CET writes our Lua
errors to nightcitynet.log beside init.lua. Under Mod Organizer 2 they
land in MO2's *overwrite* folder instead, not in the mod folder.


LICENCE
-----------------------------------------------------------------------
NightCityNet is (c) 2026 blackpotoftea. Free to use, modify and share
for NON-COMMERCIAL purposes: credit the author, say what you changed,
and link back to the original release. Selling it, putting it behind a
paywall or otherwise monetizing it needs written permission first -
blackpotoftea.mods@gmail.com.

Full terms: licenses\LICENSE.txt.


CREDITS
-----------------------------------------------------------------------
Inspired by these mods. Thank you to their authors - go and endorse
them.

  Night City Allies - Immersive Companion System
    https://www.nexusmods.com/cyberpunk2077/mods/27625

  The Grid (Custom Street Light Hours - Weather Effects - Blackouts)
    https://www.nexusmods.com/cyberpunk2077/mods/34592


THIRD PARTY
-----------------------------------------------------------------------
This build redistributes ONNX Runtime (stt\onnxruntime_fateless.dll), lbug_shared.dll, the
all-MiniLM-L6-v2 sentence embedder, the OpenSSL / SQLite
runtimes, whisper.cpp / ggml (stt\), and SkyrimNet's engine
(stt\FatelessAiEngine.dll, under licenses\FatelessAiEngine-LICENSE.txt), and FFmpeg (stt\av*.dll,
stt\swresample-6.dll, LGPL 2.1, unmodified; source at ffmpeg.org). They keep their own licences, which are in
licenses\ and must travel with these files.
Nothing above overrides them.
