--[[
panels/VBody.lua -- spawn a body wearing the baked V-body look.

SPAWNED, NEVER RE-DRESSED. An appearance change on a live body tears down and rebuilds its
components while it is streamed in, animating and in V's party: four presses in four seconds left two
sets of meshes drawn over each other and the next raw ChangeResource on top took the process down
(2026-09-20). The spawn path pins the look before the body exists -- `es.appearanceName` on the spec,
which is what Promote and every arrival already use -- so nothing is ever rebuilt under the engine.

The look itself comes from the archive tools/make_vbody_npc.py bakes: her face, V's body, V's arms.
POC, disposable with it -- docs/design/vbody-on-npc.md, whose section 5 is the teardown list.
]]

local VBody = {}

local Ui = require('debug/Ui')
local section, help, tip = Ui.section, Ui.help, Ui.tip
local Bridge = require('debug/Bridge')
local _pending, _live = Bridge.pending, Bridge.live
local AIControl = require('npc/AIControl')

-- The appearance the bake adds, and the crowd record whose entity carries it. The record matters:
-- `Character.SexworkerFemale.entityTemplatePath` is EP1's entity, not the base game's, and the look
-- only exists on the entity the patch reached (docs/design/vbody-on-npc.md section 3a).
local LOOK   = 'service__sexworker_wa_doll_01_ncn_vbody'   -- Kayla's own look (persisted_npcs)
local RECORD = 'Character.SexworkerFemale'
local KEY    = 'ncn_vbody'          -- the copy key: DeleteCopies takes this key's bodies as a group

local _look, _record = LOOK, RECORD
local _status = ''                  -- the last answer, on screen

function VBody.Init(_) end

--- Session-scoped: the copy died with the world, and saying otherwise invites a delete on a body
--- that is not ours any more.
function VBody.OnSessionEnd() _status = '' end

local function say(line)
    _status = line
    print('[NCN][vbody] ' .. line)
end

local function spawn()
    local id, why = AIControl.SpawnCopyNearV(KEY, {
        spec   = { record = _record, appearance = _look },
        follow = false,
        keep   = false,          -- a probe body, not somebody we are promoting
        glitch = false,
        dist   = 2.5,
        onSpawned = function() say('spawned, wearing ' .. _look); return true end,
        onFailed  = function(w) say('never became a body -- ' .. tostring(w)) end,
    })
    if not id then say('refused -- ' .. tostring(why)) end
end

local function despawn()
    local ok, done = pcall(AIControl.DeleteCopies, KEY)
    if not ok then say('delete threw: ' .. tostring(done)) return end
    say(done and 'copy deleted' or 'delete refused -- nothing deleted')
end

function VBody.Draw()
    if not section('V body (spawn a copy wearing the baked look)',
                   'Spawns a body with the look pinned before it exists. Nothing is applied to a '
                   .. 'live NPC -- that rebuilds a streamed body and has crashed the game.', false) then
        return
    end

    ImGui.SetNextItemWidth(Ui.S(430))
    _look = ImGui.InputText('look##vblook', _look, 256)
    ImGui.SetNextItemWidth(Ui.S(280))
    _record = ImGui.InputText('record##vbrec', _record, 128)
    tip('The record decides which ENTITY template the game loads, and the look only exists on the',
        'entity our patch reached. Character.SexworkerFemale resolves to EP1\'s sexworker entity --',
        'read it with `python tools/tweakdb.py fields <record>` rather than assuming the base game.')

    if ImGui.Button('Spawn##vb', 0, 0) then
        _pending[#_pending + 1] = spawn
    end
    ImGui.SameLine()
    if ImGui.Button('Delete##vb', 0, 0) then
        _pending[#_pending + 1] = despawn
    end
    help('Spawn, look at her, then Delete. The body is transient: no row, no promotion, no follow.')

    if _status ~= '' then ImGui.Text('  ' .. _status) end

    -- The roster is here only to say who is standing around; nothing in this tab touches them.
    local party = _live.party or {}
    if #party > 0 then
        ImGui.Separator()
        for _, m in ipairs(party) do
            ImGui.Text(('  %-18s %-9s %s'):format(tostring(m.name or '?'), tostring(m.how or '?'),
                       m.hasBody and '' or '(streamed out)'))
        end
    end
end

return VBody
