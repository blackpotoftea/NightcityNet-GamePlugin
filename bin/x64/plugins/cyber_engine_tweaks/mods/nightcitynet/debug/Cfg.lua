--[[
debug/Cfg.lua -- read/write the handful of config keys the debug panels can edit.

Reads are the DLL's merged view (config.defaults.json with the player's config.user.json over it)
and writes go through the DLL into the user file, so an edit here both applies live and survives a
restart and an update (docs/design/config-user-file.md). The lazily-loaded cache of each value
belongs to the panel that edits it, not to this module.
]]

local _json = require('lib/json')


-- Voice master volume <-> config audio.volume (the DLL's own file, so a change here both applies
-- live via NCN.SetAudioVolume and persists for the next launch).

-- FIELDS, NOT LOCALS. These eight are declared straight onto _cfg rather than as `local function`s
-- for two limits at once: LuaJIT caps a function at 120 UPVALUES (Draw captured all eight) and the
-- main chunk at 200 LOCALS (this file sits near it). A table costs one of each instead of eight, and
-- adding _cfg as a ninth local was what tipped the chunk past 200 the first time round.
local _cfg = {}

-- ONE READER, AND IT IS THE DLL'S TOO: config.defaults.json with the user file merged over it. CET's
-- sandbox cannot reach r6\config, so an io.open here would read the defaults and miss every edit.
-- (ok, table) as pcall returns it; false when the native is absent or the defaults did not read.
function _cfg.read()
    local raw = require('NCNNatives').ReadConfig()
    if type(raw) ~= 'string' or raw == '' then return false end
    return pcall(function() return _json.decode(raw) end)
end

-- ONE WRITER, AND IT IS THE DLL'S. Every panel edit goes through ConfigApi::SetValue -- the same
-- function the browser panel's /api/set calls -- instead of Lua rewriting the whole file.
--
-- The read-decode-patch-encode-write these accessors used to do was wrong in three silent ways:
--
--   ORDER. cet/lib/json.lua encodes objects with pairs(), so every write reshuffled the file. The
--     browser panel's schema is a WALK of that file, so the order IS its field order -- a Lua write
--     scrambled the settings page. And `_comment_<section>` is a section's help text, which only
--     works while it sits beside what it documents. Measured: 22,274 bytes in, 21,297 out, zero
--     newlines, `_comment_overview` no longer first.
--   VALIDATION. Nothing refused an unknown key (a typo minted a setting nothing reads) or a type
--     change. Config.cpp reads with typed .value(), so a number that became a string does not
--     error -- it falls back to the default and the knob quietly stops working.
--   SECRETS. This file holds the only copy of the api_key. SetValue refuses to touch a secret;
--     a whole-file re-encode from Lua was one encoder bug away from losing it.
--
-- READS stay in Lua. Decoding is lossless; it is only the round-trip that destroys the file.
--
---@param dottedId string  e.g. 'ui.follow_enabled', 'spacing.outdoor.distance'
---@param value boolean|number|string
---@return boolean ok, string|nil err, string|nil applies
function _cfg.set(dottedId, value)
    local enc
    if type(value) == 'boolean' then
        enc = value and 'true' or 'false'
    elseif type(value) == 'number' then
        -- %.17g round-trips a double exactly and still prints 3.5 as "3.5". tostring() is
        -- %.14g and would quietly lose the last places on a tuned value.
        enc = string.format('%.17g', value)
    elseif type(value) == 'string' then
        enc = _json.encode(value)   -- quoting and escaping, not concatenation
    else
        return false, 'unsupported value type: ' .. type(value)
    end

    local r
    pcall(function() r = require('NCNNatives').ConfigSet(dottedId, enc) end)
    if type(r) ~= 'table' then
        -- SAY SO. A missing native is the one failure that looks exactly like "the panel does not
        -- work", and this project has already lost time twice to a silently absent NCN_ function.
        return false, 'NCN_ConfigSet unavailable -- rebuild the DLL (deploy.ps1 -Build) and restart'
    end
    if not r.ok then return false, tostring(r.error) end
    return true, nil, r.applies
end

-- Report a refusal once, at the call site, rather than returning a bare false nobody prints.
--
-- SYNCHRONOUS, AND THE CALLER QUEUES. Every writeX below reaches NCN_ConfigSet, which is the game
-- thread's (debug/Bridge.lua); the panels wrap the call in _pending rather than this file requiring
-- Bridge. Two reasons: the return is a verdict the caller prints, which deferring would turn into a
-- promise nobody waits for (cet/tests/test_cfg_set.lua pins it), and a config helper has no business
-- depending on the debug menu's threading seam. test_debug_panels' pass 4 is what checks the panels.
local function setOrWarn(dottedId, value)
    local ok, err = _cfg.set(dottedId, value)
    if not ok then print('[NCN][cfg] ' .. dottedId .. ' NOT saved: ' .. tostring(err)) end
    return ok
end

function _cfg.readVoiceVol()
    local ok, c = _cfg.read()
    if ok and type(c) == 'table' and type(c.audio) == 'table'
       and type(c.audio.volume) == 'number' then
        return c.audio.volume
    end
    return 2.5
end
function _cfg.writeVoiceVol(v) return setOrWarn('audio.volume', v) end

-- audio.sfx_volume: body sounds and moans, one fader, 1.0 by default.
function _cfg.readSfxVol()
    local ok, c = _cfg.read()
    if ok and type(c) == 'table' and type(c.audio) == 'table'
       and type(c.audio.sfx_volume) == 'number' then
        return c.audio.sfx_volume
    end
    return 1.0
end
function _cfg.writeSfxVol(v) return setOrWarn('audio.sfx_volume', v) end

-- Scene-suppression threshold <-> config.json ui.scene_suppress_tier (read by init.lua at load).
function _cfg.readSceneTier()
    local ok, c = _cfg.read()
    if ok and type(c) == 'table' and type(c.ui) == 'table'
       and type(c.ui.scene_suppress_tier) == 'number' then
        return c.ui.scene_suppress_tier
    end
    return 3
end
function _cfg.writeSceneTier(v) return setOrWarn('ui.scene_suppress_tier', v) end

-- Follow-actions enabled flag <-> config.json ui.follow_enabled (read by init.lua at load).
function _cfg.readFollowEnabled()
    local ok, c = _cfg.read()
    if ok and type(c) == 'table' and type(c.ui) == 'table'
       and type(c.ui.follow_enabled) == 'boolean' then
        return c.ui.follow_enabled
    end
    return true
end
function _cfg.writeFollowEnabled(v) return setOrWarn('ui.follow_enabled', v == true) end

-- Followers ride the lift with V <-> config.json ui.elevator_ride (read by init.lua at load, and
-- flipped live from the NpcControl panel). Through setOrWarn like every other write: a refused key
-- or a stale DLL is the one failure that looks exactly like "the panel does not work".
function _cfg.writeElevatorRide(v) return setOrWarn('ui.elevator_ride', v == true) end

function _cfg.writeSubtitlePlayerInput(v) return setOrWarn('ui.subtitle_player_input', v == true) end

-- The game paused while the chat box is open <-> config.json ui.input_pause (flipped live from Internals).
function _cfg.writeInputPause(v) return setOrWarn('ui.input_pause', v == true) end
-- The chat box's place <-> ui.input_x/input_y and ui.input_w/input_h: a config apply re-reads them, so unsaved it reverts.
function _cfg.writeInputPos(x, y) return setOrWarn('ui.input_x', x) and setOrWarn('ui.input_y', y) end
function _cfg.writeInputSize(w, h) return setOrWarn('ui.input_w', w) and setOrWarn('ui.input_h', h) end

-- Standing a downed companion up again <-> config.json down.auto_recover. Same shape as the two
-- above: the runtime flag moves now, the file keeps it across a restart.
function _cfg.writeAutoRecover(v) return setOrWarn('down.auto_recover', v == true) end

-- SMS backfill on session activation <-> config.json phone.ingest_on_load. NCN.ArmPhone reads
-- the file fresh on every activation, so a write here is the whole switch: off, and the next load
-- skips the sweep of every rostered thread through the judge -- what a test reload does not want.
-- Absent or unparseable reads as OFF, because that is what Arm does with it (`== true`).
function _cfg.readIngestOnLoad()
    local ok, c = _cfg.read()
    return ok and type(c) == 'table' and type(c.phone) == 'table'
       and c.phone.ingest_on_load == true
end
function _cfg.writeIngestOnLoad(v) return setOrWarn('phone.ingest_on_load', v == true) end

function _cfg.readPlayerVoice()
    local ok, c = _cfg.read()
    if ok and type(c) == 'table' and type(c.tts) == 'table'
       and type(c.tts.player_voice) == 'boolean' then
        return c.tts.player_voice
    end
    return true
end
function _cfg.writePlayerVoice(v) return setOrWarn('tts.player_voice', v == true) end

-- The microphone <-> config.json stt.* (read by the DLL). Defaults mirror Config.h's SttConfig.
function _cfg.readMic()
    local out = { backend = 'none', device = '', duck = false, gain = 0.2 }
    local ok, c = _cfg.read()
    local st = ok and type(c) == 'table' and c.stt
    if type(st) ~= 'table' then return out end
    if type(st.backend) == 'string' then out.backend = st.backend end
    if type(st.device) == 'string' then out.device = st.device end
    if type(st.duck_voices) == 'boolean' then out.duck = st.duck_voices end
    if type(st.duck_gain) == 'number' then out.gain = st.duck_gain end
    return out
end
function _cfg.writeMicDuck(v) return setOrWarn('stt.duck_voices', v == true) end
function _cfg.writeMicDuckGain(v) return setOrWarn('stt.duck_gain', v) end

-- Vanilla-bark filter -> config.json ui.bark_mute_*. WRITE ONLY: native applies these on every load
-- (NCN_Configure), and the panel reads what is in force from native, so this side only persists a change.
local BARK_TIERS = { conversation = true, carried = true, bystanders = true }

function _cfg.writeBarkMute(tier, v)
    -- The tier whitelist stays HERE, not in the DLL: SetValue would refuse an unknown key anyway,
    -- but it would refuse it as "unknown setting ui.bark_mute_typo", which reads like a missing
    -- config entry rather than a caller passing a tier that does not exist.
    if BARK_TIERS[tier] == nil then return false end
    return setOrWarn('ui.bark_mute_' .. tier, v == true)
end

-- Measured phoneme timing <-> config.json tts.phoneme_timestamps (read by the DLL, not init.lua:
-- Config.cpp parses tts.phoneme_timestamps, so this key lives under `tts`, not `ui`).
function _cfg.readPhonemeTs()
    local ok, c = _cfg.read()
    if ok and type(c) == 'table' and type(c.tts) == 'table'
       and type(c.tts.phoneme_timestamps) == 'boolean' then
        return c.tts.phoneme_timestamps
    end
    return true
end
function _cfg.writePhonemeTs(v) return setOrWarn('tts.phoneme_timestamps', v == true) end

-- WHO HAS TO FINISH before a scene winds down <-> config.json intimacy.end_on. Read by the DLL's
-- arousal model, not init.lua, so a change here reaches it through NCN.Configure on the next
-- generation poll -- and the default stays `all_climax`, both of them.
-- The three values are the model's own (Arousal.h EndConditionMet); nothing translates them.
local END_ON = { all_climax = true, first_climax = true, manual = true }

--- Seconds from nothing to a climax at full stimulation -- the pace of a whole scene, since every
--- other rate in the model divides by it. Read from disk rather than defaulted: a slider anchored to
--- a literal writes that literal back on its first nudge and undoes whatever was configured.
function _cfg.readTimeToPeak()
    local ok, c = _cfg.read()
    if ok and type(c) == 'table' and type(c.intimacy) == 'table'
       and tonumber(c.intimacy.time_to_peak_s) then
        return tonumber(c.intimacy.time_to_peak_s)
    end
    return 90.0
end

--- The hard ceiling on a scene, in seconds. Since the gauge climbs on strokes, this -- not
--- time_to_peak_s -- is what decides how long an unfinished scene runs before it stops itself.
function _cfg.readMaxScene()
    local ok, c = _cfg.read()
    if ok and type(c) == 'table' and type(c.intimacy) == 'table'
       and tonumber(c.intimacy.max_scene_s) then
        return tonumber(c.intimacy.max_scene_s)
    end
    return 100.0
end

function _cfg.readEndOn()
    local ok, c = _cfg.read()
    if ok and type(c) == 'table' and type(c.intimacy) == 'table'
       and END_ON[c.intimacy.end_on] then
        return c.intimacy.end_on
    end
    return 'all_climax'
end
function _cfg.writeEndOn(v)
    -- Refused HERE so the message names the mode. SetValue would refuse an unknown VALUE nowhere at
    -- all -- the key exists and the type matches, so a typo would reach disk and the model would
    -- read it as "not first_climax, not manual" and silently mean both.
    if not END_ON[v] then
        print('[NCN][cfg] intimacy.end_on: no such mode "' .. tostring(v) .. '"')
        return false
    end
    return setOrWarn('intimacy.end_on', v)
end


-- Follow spacing <-> data/config.json `spacing.<profile>.<key>`. Read back through Spacing rather
-- than from here: the defaults live in the module, so a profile the file does not mention still has
-- numbers, and re-reading the file would report nil for it.
function _cfg.writeSpacing(profileId, key, value)
    if type(profileId) ~= 'string' or type(key) ~= 'string' then return false end
    -- SetValue refuses a key the file does not already have, which is why the shipped `spacing`
    -- block lists distance/tolerance for every profile. That refusal is the point: the old Lua
    -- version happily minted `spacing.<typo>.distance`, a write that reached disk and that
    -- Spacing.Configure then ignored forever.
    return setOrWarn('spacing.' .. profileId .. '.' .. key, value)
end

-- APPLY NOW instead of waiting for the poll.
--
-- Redundant with init.lua's edit poll, which hands the block to the DLL the same way; a slider you just
-- released should move the follower now, not on the poll's cadence. Idempotent.
function _cfg.applySpacing()
    local ok, c = _cfg.read()
    if not ok or type(c) ~= 'table' then return end
    local applied, why = require('NCNNatives').WriteSpacingConfig(c.spacing)
    if not applied then print('[NCN][cfg] spacing not applied: ' .. tostring(why)) end
end

-- ONE UPVALUE INSTEAD OF EIGHT.
--
-- LuaJIT caps a function at 120 UPVALUES, and DebugMenu.Draw() -- a single ~3000-line function over
-- a file with 193 module-level locals -- went past it. The whole mod then failed to load, because
-- `require` on a module that will not COMPILE returns nil rather than throwing: init.lua indexed a
-- nil DebugMenu, and CET reported one line ("Mod nightcitynet failed to load!") with no cause. The
-- real message sat in the mod's OWN log the whole time:
--
--   DebugMenu.lua:6272: function at line 3144 has more than 120 upvalues
--
-- Every one of these config accessors is called exactly ONCE inside Draw, so reaching them through
-- a table costs one upvalue for the eight -- and they are declared straight onto `_cfg` above rather
-- than assigned into it here, which also returns eight LOCALS to a chunk that is near the 200 cap.
--
-- This buys headroom, it does not remove the ceiling: Draw is the wrong shape and every section
-- added to it spends another upvalue. Splitting it is the actual fix.

return _cfg
