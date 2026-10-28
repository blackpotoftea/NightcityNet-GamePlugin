-- VoiceWait.lua — "[NCN: Processing ...]" over the head of somebody whose voice is being cloned.
--
-- The brain HOLDS a first reply while it clones that character's voice from the game's own VO, so
-- their first word is in their own voice (docs/design/dynamic-voice-pool.md §4). Measured, that is
-- 6.4-10.8 s. A silent NPC for that long after V speaks reads as a broken mod, and until now the
-- bridge showed nothing at all: `thinking` was handled with the comment "Nothing shown."
--
-- NOT A CAPTION. It uses the caption queue's transient-status path (NCN.ShowStatus, the DLL's
-- subtitle/CaptionQueue) rather than its voice-paced lanes, because no audio cue will ever arrive for
-- it. The queue still owns the overhead handle, so the marker and a dialogue caption cannot remain up
-- over the same body.
--
-- WE OWN THE HIDE. Nothing expires an overhead line (overhead-subtitles.md §6): every exit has to
-- come back here -- the reply starting, the turn ending or erroring, the deadline passing, a
-- refusal, and the session going away. A clone that dies mid-flight would otherwise park
-- "[NCN: Processing ...]" over that NPC's head permanently.
local VoiceWait = {}

local TEXT = '[NCN: Processing ...]'

local Lifecycle
local NCN
-- [npcId] = { [holder] = true }: who is still waiting behind that bubble. Two can at once -- the NPC's
-- own clone ('turn') and V's clone, which holds the NPC's reply behind V's line ('player').
local _up = {}
local _n  = 0       -- how many we have raised this session; diagnostics only

local function statusUp(npcId)
    return NCN ~= nil and NCN.CheckStatusUp ~= nil and NCN.CheckStatusUp(npcId) == true
end

function VoiceWait.Init(d)
    Lifecycle = d and d.Lifecycle
    NCN       = d and d.NCN
    -- The world going away is an exit like any other, and the one no caller can be relied on to
    -- reach: a fast travel mid-clone leaves the turn unfinished and the bubble owed.
    if Lifecycle and Lifecycle.OnDeactivate then
        Lifecycle.OnDeactivate(function() VoiceWait.Clear() end)
    end
end

--- Raise it over `body`. Idempotent per npcId: a second wait for the same person raises nothing new,
--- because the brain de-duplicates the clone behind it too -- it only adds `holder` (default 'turn').
function VoiceWait.Show(npcId, body, name, holder)
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    holder = holder or 'turn'
    if _up[npcId] and statusUp(npcId) then
        _up[npcId][holder] = true
        return true
    end
    _up[npcId] = nil
    if not IsDefined(body) then return false, 'no body' end

    if NCN == nil or NCN.ShowStatus == nil then return false, 'no status natives' end
    local ok, why = NCN.ShowStatus(npcId, body, name, TEXT)
    if not ok then return false, why end
    _up[npcId] = { [holder] = true }
    _n = _n + 1
    return true
end

--- Take it down. ONE person's, and only theirs: `Hide(nil)` used to mean "clear everyone", which is a
--- footgun under three call sites that all pass `ev.npcId` -- one event arriving without the field
--- would have taken down somebody else's live marker. Teardown calls Clear(), which says so.
--- With `holder`, only that wait lets go and the bubble stays while another still holds it: the turn
--- can finish while V's clone keeps the NPC's reply waiting. Without it every wait is over -- they
--- spoke, or the turn failed.
function VoiceWait.Hide(npcId, holder)
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    local held = _up[npcId]
    if not held then return true end            -- never raised, or already down: not a failure
    if holder ~= nil then
        held[holder] = nil
        if next(held) ~= nil then return true end
    end
    local ok, why = NCN.HideStatus(npcId)
    if ok then _up[npcId] = nil end
    return ok, why
end

function VoiceWait.Clear()
    local n = 0
    local failed = {}
    for npcId, holders in pairs(_up) do
        if NCN and NCN.HideStatus and NCN.HideStatus(npcId) then
            n = n + 1
        else
            failed[npcId] = holders
        end
    end
    _up = failed
    return n
end

--- Is one up for this person? Diagnostics and tests; nothing branches on it in the turn path.
function VoiceWait.IsUp(npcId)
    return _up[npcId] ~= nil and statusUp(npcId)
end

--- How many are up now, and how many have been raised this session.
function VoiceWait.Stats()
    local live = 0
    for npcId in pairs(_up) do
        if VoiceWait.IsUp(npcId) then live = live + 1 else _up[npcId] = nil end
    end
    return live, _n
end

--- Tests only.
function VoiceWait.__reset() _up, _n = {}, 0 end

--- What the bubble says. Exported so a test asserts the shipped string rather than its own copy.
VoiceWait.TEXT = TEXT

return VoiceWait
