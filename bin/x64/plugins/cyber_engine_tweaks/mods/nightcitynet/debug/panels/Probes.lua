--[[
panels/Probes.lua -- one-shot reads. What does the game actually let us SEE about this NPC?

Every probe also goes to data/probe.log: the point of a probe is that somebody else reads it, and
forty lines of RTTI is not something a human should have to select and copy out of a console.
]]

local Probes = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending
local _live    = Bridge.live      -- sampled on the game thread; Draw may READ it and nothing else
local Probe = require('debug/Probe')
local runProbe = Probe.Run
local probeWrite = Probe.Write
local TargetingProbes = require('debug/TargetingProbes')   -- workspot / anim / voice / nearby-workspot probes
local VendorProbes    = require('debug/VendorProbes')      -- the two vendor probes
local NCN             = require('NCNNatives')              -- ReadLook: what the body is wearing NOW
local Eid             = require('identity/Eid')
local ItemProbes      = require('debug/ItemProbes')        -- can an item move between two bodies
local InventoryProbes = require('debug/InventoryProbes')   -- do vanilla item cards work in our popup
local Bodies          = require('identity/Bodies')

-- WATCH ONE BODY FOR 60 S (docs/design/bodies-by-id.md §7 P1/P2): does a held ref still resolve, does
-- its id, and does the registry still own it. `_watchGen` retires a watch when the button is pressed again.
local _watchGen = 0
local function watchBody(npc)
    _watchGen = _watchGen + 1
    local gen, ref = _watchGen, Bodies.Ref(npc)
    local okI, id = pcall(function() return npc:GetEntityID() end)
    if not ref or not okI then return { 'could not read the body or its id' } end
    local eid, epoch, t, last = Bodies.Key(ref), Bodies.Epoch(), 0, ''
    require('lib/Cron').Every(1.0, function(timer)
        t = t + 1
        -- The epoch first: after a load neither the ref nor the id may be asked anything.
        if gen ~= _watchGen or Bodies.Epoch() ~= epoch or t > 60 then
            print(('[NCN][bodywatch] %s end (%s)'):format(tostring(eid),
                gen ~= _watchGen and 'replaced' or (t > 60 and '60 s' or 'session changed')))
            timer:Halt()
            return
        end
        local held = Bodies.Get(ref) ~= nil
        local okF, found = pcall(function() return IsDefined(Game.FindEntityByID(id)) end)
        local who, kind = require('NCNNatives').BodyOwner(eid)
        local line = ('held=%s byId=%s registry=%s'):format(tostring(held),
            okF and tostring(found) or ('threw: ' .. tostring(found)),
            who and (who .. '/' .. tostring(kind)) or 'none')
        if line ~= last or t % 10 == 0 then
            print(('[NCN][bodywatch] %s +%ds %s'):format(tostring(eid), t, line))
            last = line
        end
    end)
    return { 'watching ' .. tostring(eid) .. ' for 60 s -- [NCN][bodywatch] lines in nightcitynet-lua.log',
             'delete the copy (tell them to leave), or walk out of range and back, while it runs' }
end

local _NCN, _Bodies, _factBench, _factHook, _factWatch, _factWatchStop, _json, _reminderProbe

-- RedFS status lives in Bridge's live cache now (`_live.redfs`), sampled once a second off the game
-- thread. The three locals that used to hold it here -- value, timestamp, in-flight flag -- were this
-- panel keeping its own copy of what the sampler already does for every other live value.
local _outfit      = {}                  -- last outfit dump lines (render-thread-safe strings)
local _outfitName  = ''                  -- exact appearance name to Apply (Outfit panel)
local _bodyScanFilter = ''               -- archive-path substring for the body scan; '' = \mod\
local _coldRecord = 'Character.Panam'    -- whose archives the cold outfit read asks about
-- Depot path of the body mesh to swap TO. Empty means NCNSwapBody's vanilla default; the way to fill
-- it is to aim at whoever already has the body you want and press "RedFS: this body", which prints
-- the resolved path. Kept at file level like every other input here -- a Draw local resets each frame.
local _bodyMeshPath = ''
-- Chunks to hide on the selected tier-0 component ("1,3,5"). The stepper answers "which chunk is
-- this", this answers "does that SET read right" -- the shape a cover rule ships as.
local _maskRegions  = '1,3,5'
-- Depot glob for the garment search, and the last result. The default is a whole SET, not a garment
-- and not one slot: `base\characters\garment\<set>\` is an authored wardrobe spanning torso, legs and
-- feet, so one search yields a coherent outfit and the pieces belong together. A `\torso\*dress*`
-- pattern was here first and could only ever return a top -- she got a dress and no shoes.
-- No body-type token in it on purpose: the filter reads that off the NPC, so the same pattern
-- dresses a `ma` NPC from the same set. Swap the set name to change the look
-- (citizen_formal, citizen_casual, gang_voodoo, gang_tyger_claws, citizen_service, ...).
local _dressPattern = 'base\\characters\\garment\\citizen_formal\\*.mesh'
local _dressFound   = {}
-- Occasion categories, read from data/outfit_categories.json on first Draw (not at require time --
-- the file is read through io.open, and the panel must still draw if it is missing).
local _outfitCatNames = {}
local _outfitCatIdx   = 1
-- POINTS OF INTEREST finder (NCN_PoiNear over the offline-baked whole-map grid). NCN_PoiNear takes
-- any x,y,z, so this works from V OR any NPC -- an NPC can look up what is around ITSELF, exactly
-- like V. It covers the ENTIRE map whether streamed or not and is O(1) for a fixed radius.
--
-- PoiNearPos(x,y,z, radius, maxN, kinds) -> decoded POI table (nearest first) or {}. THE reusable
-- seam: the context build can call it with an NPC's position to feed "what's nearby" into the prompt.
-- kinds is "" for all, or a comma list of kind names ("vendor,food,bar").
local function PoiNearPos(x, y, z, radius, maxN, kinds)
    local raw
    pcall(function() raw = Game.NCN_PoiNear(x, y, z, radius, maxN, kinds or '') end)
    local okJ, pois = pcall(function() return _json.decode(raw) end)
    if okJ and type(pois) == 'table' then return pois end
    return {}
end

-- Collapse co-located same-kind POIs into ONE place. The world authors many spots per building
-- (one motel = 11 'hotel' records: shop fasades, crowd, entrances), so a raw list reads as many
-- places when there is one. Greedy nearest-first: each unclustered POI seeds a place; later
-- same-kind POIs within radiusM of the seed fold into it. rep = the seed (nearest). Nearest-first.
-- Exported so the context build can reuse it -- an NPC should hear "a motel nearby", not 11 spots.
local function clusterPois(pois, radiusM)
    local r2 = (radiusM or 40.0) ^ 2
    local clusters, used = {}, {}
    for i, p in ipairs(pois) do
        if not used[i] then
            used[i] = true
            local c = { rep = p, count = 1 }
            for j = i + 1, #pois do
                local q = pois[j]
                if not used[j] and q.kind == p.kind then
                    local dx, dy, dz = (q.x or 0) - (p.x or 0), (q.y or 0) - (p.y or 0),
                                       (q.z or 0) - (p.z or 0)
                    if (dx * dx + dy * dy + dz * dz) <= r2 then
                        used[j] = true
                        c.count = c.count + 1
                    end
                end
            end
            clusters[#clusters + 1] = c
        end
    end
    return clusters
end

-- Finder UI state (persists across frames -- must be file-level upvalues, not Draw locals).
local POI_KINDS = { '(any)', 'bar', 'clinic', 'clothing', 'community', 'convenience', 'danger',
    'district', 'entrance', 'event', 'fasttravel', 'food', 'gang', 'homeless', 'hotel', 'interior',
    'other', 'performer', 'questmarker', 'residence', 'ripperdoc', 'seating', 'spawner', 'spot',
    'vendor', 'weapons' }
local POI_SCOPES  = { 'Nearby', 'District', 'Map' }
-- Three scopes = three radii. Map uses a radius bigger than the whole grid, so the native's cell
-- ring clamps to the grid and it returns the nearest of the kind ANYWHERE (still one pass).
-- District is radius-APPROXIMATED: the grid has no per-POI district tag, so ~600 m stands in for it.
local POI_SCOPE_R = { 150.0, 600.0, 30000.0 }
local POI_ORIGINS = { 'V', 'Target' }
local _poiKindIdx, _poiScopeIdx, _poiOriginIdx = 1, 1, 1  -- 1-based into the lists above
local _poiFindOut = {}   -- result lines rendered in the panel (plain Lua table -> render-thread safe)


-- Runs on the _pending drain (onUpdate), NOT in Draw: it touches game entities + natives.
local function poiFind()
    _poiFindOut = {}
    local function panel(s) _poiFindOut[#_poiFindOut + 1] = tostring(s) end
    local who = POI_ORIGINS[_poiOriginIdx] or 'V'

    local ent
    if who == 'V' then
        pcall(function() ent = Game.GetPlayer() end)
    else
        ent = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
        if not IsDefined(ent) then panel('no look-at NPC -- aim at one in gameplay first'); return end
    end
    local pos
    pcall(function() pos = ent:GetWorldPosition() end)
    if not pos then panel('could not read ' .. who .. ' position'); return end

    local kind   = POI_KINDS[_poiKindIdx] or '(any)'
    local csv    = (kind == '(any)') and '' or kind
    local scope  = POI_SCOPES[_poiScopeIdx] or 'Nearby'
    local radius = POI_SCOPE_R[_poiScopeIdx] or 150.0
    local pois   = PoiNearPos(pos.x, pos.y, pos.z, radius, 80, csv)
    -- One building = many authored spots; collapse them so a place is counted ONCE.
    local places = clusterPois(pois, 40.0)

    local scopeLabel = (scope == 'Map') and 'across the map'
                    or (scope == 'District') and 'in district (~600m)'
                    or 'nearby (150m)'
    local hdr = ('%s %s from %s: %d place(s) (%d spots)'):format(kind, scopeLabel, who,
        #places, #pois)
    panel(hdr)

    -- panel shows the nearest 14 PLACES; full place list -> probe.log
    local out = { '', '=== POI find: ' .. hdr .. ' ===',
        ('%s at (%.1f, %.1f, %.1f)'):format(who, pos.x, pos.y, pos.z) }
    for i, c in ipairs(places) do
        local p = c.rep
        local s = ('  %6.1fm  %-11s %-18s %s%s'):format(tonumber(p.dist) or 0, tostring(p.kind),
            tostring(p.label), tostring(p.tag), (c.count > 1) and (' (x' .. c.count .. ')') or '')
        out[#out + 1] = s
        if i <= 14 then panel(s) end
    end
    if #places > 14 then panel(('  ...(+%d more in probe.log)'):format(#places - 14)) end
    probeWrite(out)
    print('[NCN] ' .. hdr)
end

-- ---------------------------------------------------------------------------------------------
-- WHERE IS EVERYONE, AND HOW DO WE KNOW (NCN_Locator*, native/src/world/EntityLocator.h).
--
-- All three run on the _pending drain, never in Draw: they read bodies and call natives.
-- ---------------------------------------------------------------------------------------------

-- OUTFIT dump (game thread via runProbe): what the aimed NPC wears NOW (appearance + slot items ->
-- the ctx 'wearing' line), plus the pre-built appearances it can switch to, tagging any underwear/naked
-- look. The switch menu loads a resource async, so a first press may report 'loading' -- press again.
-- `slots` overrides the attachment slots walked, and exists for V: EquipmentEx moves the player's
-- garments into its own (docs/design/reading-v.md §4a). nil = the vanilla seven, which is every NPC.
local function outfitLines(npc, slots)
    -- `heavy` = chunkMask per component. The prompt path leaves it off; the dump is the one consumer, below.
    local ap, apWhy = NCN.ReadLook(Eid.Of(npc), { slots = slots, heavy = true })
    local L  = {}
    if not ap then return { 'not read: ' .. tostring(apWhy) } end
    L[#L + 1] = 'appearance  : ' .. (ap.appearanceName ~= '' and ap.appearanceName or '(none)')
    -- THE THREE FIELDS THE PROMPT ACTUALLY READS, each on its own row. They used to be collapsed into
    -- one line, so a dump could not show that we HAD detected something -- a see-through top read as a
    -- plain "a tank top" here while coverage was already calling it out. Show what we concluded, not
    -- just what we parsed.
    L[#L + 1] = 'wearing(ctx): ' .. (ap.wearing ~= '' and ap.wearing or '(nothing recognised)')
    L[#L + 1] = 'undressed   : ' .. (ap.undressed ~= '' and ap.undressed:upper()
                or '(no -- torso and/or legs are covered)')
    L[#L + 1] = 'coverage    : ' .. (ap.coverage ~= '' and ap.coverage
                or (ap.undressed ~= '' and '(not asked -- undressed already says it)')
                or '(nothing stands out)')
    L[#L + 1] = 'chrome      : ' .. (ap.chrome ~= '' and ap.chrome or '(no visible cyberware)')
    L[#L + 1] = 'slots (items an NPC rarely has -- clothing is usually baked):'
    for _, s in ipairs(ap.slots) do
        local v = (s.label ~= '' and s.label)
               or (s.item ~= '' and (s.item .. '  (no display name)'))
               or '(empty)'
        L[#L + 1] = string.format('  %-6s %s', s.slot, v)
    end

    -- The live mesh components ARE the baked outfit. Garment rows (name -> extracted noun) first;
    -- base-body / hair / face / proxy rows folded to a count. This is where a default look reads from.
    local garmentN, otherN = 0, 0
    -- The MATERIAL variant rides along. The component name says which garment; the material says which
    -- version -- and it is the only candidate place a property like "see-through" is written down,
    -- since `t2_055_wa_jacket__raincoat` (a clear PVC coat) is a plain "jacket" by name. Printed so a
    -- dump answers whether those names carry anything usable, instead of us guessing.
    L[#L + 1] = 'mesh components -> garment noun  [material]:'
    for _, c in ipairs(ap.components or {}) do
        if c.word ~= '' then
            garmentN = garmentN + 1
            -- `readName` says the noun came from the MESH, not this name -- a modded component over a
            -- shipped mesh. Printed because otherwise the dump cannot say where a noun came from, and
            -- that is the question this whole section exists to answer.
            L[#L + 1] = string.format('  %-30s -> %-8s [%s]%s', c.name, c.word,
                                      (c.app ~= nil and c.app ~= '') and c.app or '-',
                                      c.readName and ('  via mesh ' .. c.readName) or '')
        else
            otherN = otherN + 1
        end
    end
    if garmentN == 0 then L[#L + 1] = '  (no garment components matched)' end

    -- THE REJECTED SLOT-CODED ROWS. A component named `<letter><digit>_...` claims a body slot and we
    -- still did not count it: a tier-0 base piece, a stopword, an unknown noun. That is exactly where a
    -- garment goes missing -- a body reading "nothing on your legs" while visibly in leggings has them
    -- somewhere in here. Folding all of it into one count meant the dump could not be asked. The rest
    -- (hair, face, proxy, cyberware) stays a count, because it is never the answer.
    local rejected = {}
    for _, c in ipairs(ap.components or {}) do
        if c.word == '' and tostring(c.name):match('^%a%d_') then
            -- chunkMask on the tier-0 rows is the one that matters: a masked base body means stripping
            -- whatever covers it leaves a hole. Printed so the runtime form of the u64 is visible.
            rejected[#rejected + 1] = string.format('  %-30s [%s]  mask=%s', c.name,
                                                    (c.app ~= nil and c.app ~= '') and c.app or '-',
                                                    (c.mask ~= nil and c.mask ~= '') and c.mask or '?')
        end
    end
    if #rejected > 0 then
        L[#L + 1] = string.format('slot-coded but NOT counted as clothing (%d):', #rejected)
        for _, r in ipairs(rejected) do L[#L + 1] = r end
    end

    -- CYBERWARE-LOOKING ROWS, wherever they sit. The list above only reaches slot-coded names, and the
    -- pieces that answer "are those eyes chrome?" are FACE parts -- excluded before we ever look at
    -- them, so they vanish into the other-components count. This pulls anything whose name or material
    -- smells of cyberware back out, including rows already shown, so the question can be asked at all.
    local chrome = {}
    for _, c in ipairs(ap.components or {}) do
        local n, m = tostring(c.name or ''):lower(), tostring(c.app or ''):lower()
        if n:find('cyber', 1, true) or n:find('chrome', 1, true) or n:find('eye', 1, true)
           or n:find('implant', 1, true) or m:find('metal', 1, true) or m:find('chrome', 1, true) then
            chrome[#chrome + 1] = string.format('  %-38s [%s]', c.name,
                                                (c.app ~= nil and c.app ~= '') and c.app or '-')
        end
    end
    if #chrome > 0 then
        L[#L + 1] = string.format('cyberware-looking components (%d, incl. rows above):', #chrome)
        for _, r in ipairs(chrome) do L[#L + 1] = r end
    end
    -- EVERY REMAINING MESH, not a count. "+131 other components: base body / hair / face / proxy" is a
    -- summary that ASSUMES the answer -- and the one question it hid is the one that mattered: does this
    -- body have a leg mesh under its trousers, or are the trousers the legs? Rita Wheeler's lower half
    -- vanished when stripped and the dump could not say why, because the only thing that could have
    -- said so was inside that number. A mesh is what renders a body; anything that can render is named.
    -- Transforms, colliders, effects and slots stay a count -- they cannot be a leg.
    local meshes, plumbing = {}, 0
    for _, c in ipairs(ap.components or {}) do
        local shown = (c.word ~= '') or tostring(c.name):match('^%a%d_')
        local cls   = tostring(c.class or '')
        if not shown and (cls:find('Mesh') or cls:find('Cloth') or cls:find('Garment')) then
            meshes[#meshes + 1] = string.format('  %-38s %-28s [%s]%s', c.name, cls,
                                                (c.app ~= nil and c.app ~= '') and c.app or '-',
                                                (c.enabled == false) and '  HIDDEN' or '')
        elseif not shown then
            plumbing = plumbing + 1
        end
    end
    if #meshes > 0 then
        L[#L + 1] = string.format('other MESH components (%d) -- body, hair, face, proxy:', #meshes)
        for _, r in ipairs(meshes) do L[#L + 1] = r end
    end
    L[#L + 1] = string.format('  (+%d non-mesh components: transforms / colliders / slots / effects)',
                              plumbing)

    -- THE GAME'S OWN TAGS for the current look, off the live body (ReadLook), so they answer even while the
    -- template below is 'loading'. Which route spoke is printed: empty from a working call is a different fact.
    local tags = (ap and ap.tags) or {}
    L[#L + 1] = 'visualTags  : ' .. ((#tags > 0)
                and (table.concat(tags, ', ') .. '   [via ' .. tostring(ap.tagSource) .. ']')
                or ('(none)  ' .. ((ap and ap.tagWhy ~= '' and ap.tagWhy) or tostring(apWhy or 'all routes returned empty'))))
    local lst, lstWhy = NCN.ReadTemplateLooks(Eid.Of(npc))
    lst = lst or { status = 'none', template = '', why = tostring(lstWhy), appearances = {}, byCategory = {} }
    -- WHICH failure, not just that there was one: Rita Wheeler sat in "never loads" for a whole session looking like "slow".
    if lst.status ~= 'ok' then
        L[#L + 1] = 'template    : ' .. (lst.template ~= '' and lst.template or '(none)')
        L[#L + 1] = 'why         : ' .. (lst.why ~= '' and lst.why or '(unstated)')
    end
    if lst.status == 'loading' then
        L[#L + 1] = 'wardrobe : (template still streaming in -- press Dump again)'
    elseif lst.status ~= 'ok' then
        L[#L + 1] = 'wardrobe : (none readable for this NPC)'
    else
        -- What the animation controller switches into (undress/sleepwear/...), by category.
        local byCat = lst.byCategory
        L[#L + 1] = string.format('wardrobe : %d appearances, current=%s', #lst.appearances, lst.current)
        for _, cat in ipairs({ 'default', 'relaxed', 'sleep', 'underwear', 'nude', 'shower', 'swim', 'formal', 'towel', 'alternate' }) do
            local names = byCat[cat]
            if names then
                local show = names
                if (cat == 'alternate' or cat == 'default') and #names > 4 then
                    show = { names[1], names[2], names[3], ('...(+%d)'):format(#names - 3) }
                end
                L[#L + 1] = string.format('  %-9s x%-2d : %s', cat, #names, table.concat(show, ', '))
            end
        end
    end

    _outfit = L
    return L
end

-- WHAT THE CITY COULD KNOW ABOUT V — the native read, printed whole.
--
-- Answers the three questions in docs/design/street-cred.md §7 that no offline test can ask:
--   1. is the StreetCred STAT the level the character sheet shows? (compare `cred` with the sheet)
--   2. does it move live, or only on level-up? (press twice around a level-up)
--   3. does the style tally see anything at all on a played save?
--
-- Forces a read rather than printing the cache, so what is on screen is what the engine just said.
local function repLines()
    local L = { '== V: fame, sheet, style (native) ==' }
    if not _NCN then
        L[#L + 1] = 'NCN natives not resolved'
        return L
    end
    if not _NCN.PlayerRepRead then
        L[#L + 1] = 'NCN.PlayerRepRead missing -- stale DLL?'
        return L
    end

    local st, stWhy = _NCN.PlayerRepStatus()
    if st then
        L[#L + 1] = ('status: tick=%s sweeps=%s row=%s  facts=%s (%s tallied)%s'):format(
            tostring(st.tick), tostring(st.sweeps), tostring(st.row),
            tostring(st.styleFacts), tostring(st.styleVerdicts),
            st.why and ('  why=' .. tostring(st.why)) or '')
    else
        L[#L + 1] = 'status: ' .. tostring(stWhy)
    end

    local r, why = _NCN.PlayerRepRead()
    if not r then
        L[#L + 1] = 'read failed: ' .. tostring(why)
        return L
    end
    L[#L + 1] = ('ok=%s  eid=%s  ageMs=%s%s'):format(tostring(r.ok), tostring(r.eid or '-'),
        tostring(r.ageMs), r.why and ('  why=' .. tostring(r.why)) or '')

    local c = r.cred or {}
    if c.known then
        -- BOTH, side by side, on purpose: the raw number is what §7.1 has to compare against the
        -- character sheet, and the tier is the only half a prompt is ever allowed to see.
        L[#L + 1] = ('cred: %s  -> tier %s (%s)'):format(tostring(c.credRaw), tostring(c.tier),
                                                         tostring(c.tierName))
    else
        L[#L + 1] = 'cred: UNREADABLE (not 0 -- no tier claimed)'
    end

    -- Sheet name beside the enum name: the mapping is inferred, and this is how it gets checked.
    local SHEET = { StrengthSkill = 'Solo', ReflexesSkill = 'Shinobi', TechnicalAbilitySkill = 'Engineer',
                    IntelligenceSkill = 'Netrunner', CoolSkill = 'Headhunter' }
    local s = r.skills or {}
    L[#L + 1] = ('skills: %s of %s answered'):format(tostring(s.answered), tostring(s.asked))
    for _, group in ipairs({ { 'attributes', s.attributes }, { 'skill trees', s.proficiencies } }) do
        local names = {}
        for k, v in pairs(group[2] or {}) do
            local label = SHEET[k]
            names[#names + 1] = label and ('%s(%s)=%s'):format(label, k, tostring(v))
                                      or ('%s=%s'):format(k, tostring(v))
        end
        table.sort(names)
        L[#L + 1] = ('  %s: %s'):format(group[1], #names > 0 and table.concat(names, '  ') or '(none)')
    end

    local st2 = r.style or {}
    if st2.known then
        local axes = {}
        for k, v in pairs(st2.axes or {}) do
            -- n OF ITS CEILING, never n. The axes have wildly unequal populations (sparing 13,
            -- lethal 1), so a bare count compares the fact LIST rather than V --
            -- playstyle_facts.json _axis_imbalance.
            axes[#axes + 1] = ('%s=%s/%s'):format(k, tostring((v or {}).set), tostring((v or {}).asked))
        end
        table.sort(axes)
        -- `asked` is NOT a sample size: GetFact succeeds returning 0 for a never-set fact, so it is
        -- the whole list or nothing. It says the quests system answered, and no more than that.
        L[#L + 1] = ('style: %s set (quests system answered for %s)   %s'):format(
            tostring(st2.set), tostring(st2.asked),
            #axes > 0 and table.concat(axes, '  ') or '(no axis could be asked)')
    else
        L[#L + 1] = 'style: UNKNOWN (no verdict fact could be asked -- not "she was loud")'
    end
    return L
end

-- READ V: what an NPC would be told about the player this turn, and the raw slots behind it.
-- Answers docs/design/reading-v.md §8 -- questions no offline test can ask.
--
-- ADDRESSED TO THE LOOK-AT NPC, because two rows are about WHO is being told: `aiming at: you` and
-- `rides with you`. With no addressee they can only ever read 'someone' and false.
local function vLines()
    local t = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()

    local L = { '== what an NPC is told about V ==' }
    local whoName = '(none -- "aiming at: you" cannot be reached without one)'
    local whoEid = ''
    if IsDefined(t) then
        local ok, n = pcall(function() return tostring(t:GetDisplayName()) end)
        if not ok then print('[NCN][probe] read V: the look-at name did not read -- ' .. tostring(n)) end
        whoEid = tostring(require('identity/Eid').Of(t) or '')
        whoName = ((ok and n and n ~= '') and n or 'the look-at NPC') .. '   eid=' .. whoEid
    end
    L[#L + 1] = 'addressee   : ' .. whoName
    -- The report and the slots behind it are the DLL's (rtti/Natives_VLook.cpp, reading-v.md §8).
    local shown, why = NCN.ShowPlayerLook(whoEid)
    if not shown then L[#L + 1] = '  V not read -- ' .. tostring(why) end
    for _, ln in ipairs(shown and shown.lines or {}) do L[#L + 1] = tostring(ln) end

    local player = Game.GetPlayer()
    if not IsDefined(player) then
        L[#L + 1] = 'no player handle -- nothing else can be read'
        _outfit = L
        return L
    end
    L[#L + 1] = ''
    L[#L + 1] = '== the same dump the NPC button gives, pointed at V =='
    -- The slots the turn walks (EquipmentEx's, or nil for the base ones), so the two dumps agree.
    for _, ln in ipairs(outfitLines(player, shown and shown.slots or nil)) do L[#L + 1] = ln end

    _outfit = L
    return L
end

function Probes.Draw()
    -- =========================================================================================
    -- PROBES. These print to the CONSOLE, not the panel -- they are one-shot investigations that
    -- answer "does the game even expose X?", and their output is far too long for a UI. Each one
    -- says what question it answers, because a button labelled "FactHook" tells you nothing six
    -- weeks later.
    -- =========================================================================================
    if section('Probes: NPC & world', 'One-shot reads -> console. What does the game let us SEE about this NPC?') then
        local function queueProbe(title, fn, needNpc)
            _pending[#_pending + 1] = function() runProbe(title, fn, needNpc) end
        end

        -- Auto-sized (0,0) so labels are never clipped at any font scale.
        if ImGui.Button('NPC activity', 0, 0) then
            queueProbe('workspot probe', TargetingProbes.ProbeWorkspot, true)
        end
        ImGui.SameLine()
        if ImGui.Button('NPC anim clip', 0, 0) then
            queueProbe('anim probe', TargetingProbes.ProbeAnim, true)
        end
        ImGui.SameLine()
        if ImGui.Button('NPC voice tag##probe', 0, 0) then
            queueProbe('voice probe', TargetingProbes.ProbeVoice, true)
        end
        ImGui.SameLine()
        if ImGui.Button('Vendor stock', 0, 0) then
            queueProbe('vendor probe', VendorProbes.ProbeVendor, true)
        end
        ImGui.SameLine()
        if ImGui.Button('Vendor buy##probe', 0, 0) then
            queueProbe('vendor buy probe', VendorProbes.ProbeVendorBuy, true)
        end
        help('Workspot + Anim: what is the NPC DOING.')
        help('Voice: the voiceTag we key memory on.')
        help('Vendor: what they sell + prices, CATALOG route only -- safe to press, writes nothing to the save.')
        if ImGui.Button('Watch this body (60 s)##probe', 0, 0) then
            queueProbe('body watch', watchBody, true)
        end
        help('Logs each second: does our held ref still resolve, does its id, does the registry own it. '
             .. 'Delete the copy or walk away and back while it runs. The Perf row "Bodies.Get" is the cost side.')

        ImGui.Separator()
        -- NEARBY WORKSPOTS: what can the RUNTIME see of placed workspot nodes? Dumps the
        -- OnWorkspotStartedEvent nodeId captures (+ GetNodeTransform round-trip), sweeps
        -- entities, lists NPCs-in-workspots. Answers whether AIUseWorkspotCommand could be
        -- fed a NodeRef found at runtime, or discovery stays offline (tools/find_nodes.py).
        if ImGui.Button('Nearby workspots', 0, 0) then
            queueProbe('nearby workspots probe', TargetingProbes.ProbeNearbyWorkspots, false)
        end
        help('Workspot NODES near V: event captures, node->transform test, entity sweep.')
        help('Panam -> node: copy -> nearest captured FREE node.   -> index spot: nearest DLL-indexed spot.')
        help('Target -> index spot: the CONTROL -- look at a crowd NPC first; does a native NPC obey?')

        ImGui.Separator()
        -- WHOLE-MAP POI FINDER (NCN_PoiNear). Pick a KIND (hotel / ripperdoc / bar / ...) x a
        -- SCOPE (Nearby / District / Map) x an ORIGIN (V, or the look-at NPC -- an NPC finding
        -- what is around ITSELF), press Find. Results -> panel + probe.log. O(1) per query.
        ImGui.Text('Find POI:')
        ImGui.SameLine(); ImGui.SetNextItemWidth(S(130))
        local ki = ImGui.Combo('##poi_kind', _poiKindIdx - 1, POI_KINDS, #POI_KINDS)
        if type(ki) == 'number' then _poiKindIdx = ki + 1 end
        ImGui.SameLine(); ImGui.SetNextItemWidth(S(100))
        local si = ImGui.Combo('##poi_scope', _poiScopeIdx - 1, POI_SCOPES, #POI_SCOPES)
        if type(si) == 'number' then _poiScopeIdx = si + 1 end
        ImGui.SameLine(); ImGui.SetNextItemWidth(S(80))
        local oi = ImGui.Combo('##poi_origin', _poiOriginIdx - 1, POI_ORIGINS, #POI_ORIGINS)
        if type(oi) == 'number' then _poiOriginIdx = oi + 1 end
        ImGui.SameLine()
        if ImGui.Button('Find##poi', 0, 0) then
            _pending[#_pending + 1] = poiFind
        end
        help('Nearby = 150m.  District ~ 600m (radius-approx -- no per-POI district tag yet).  Map = nearest of the kind ANYWHERE.')
        help('Origin Target: aim at any NPC first -- proves an NPC can find its OWN surroundings.')
        for _, l in ipairs(_poiFindOut) do ImGui.Text(l) end

        ImGui.Separator()
        -- WHERE ARE WE -- V and the aimed NPC through all three location layers at once. They
        -- disagree by design, and the disagreement is the finding:
        --   district = a trigger STACK (pushed on entering an area), so it reads the parent when
        --              the trigger was never crossed -- "Kabuki" while V stands in Lizzie's Bar.
        --   region   = containment, from the offline bake. Independent of how V got there.
        --   POI      = proximity, never containment. It once put an NPC in the Atrium while V
        --              stood in the flat upstairs.
        -- One press showing all three is how that bug would have been obvious immediately.
        --
        -- ONE BUTTON. There were three -- this one, "...chain detail", and Where.lua's own
        -- "Where am I?" -- all asking where V is and all answering slightly differently. The chain
        -- detail is now printed BY this probe, and only when the chain has actually gone dark.
        --
        -- Every row carries a STATUS (OK / NONE / OFF / DARK / ERR) and the probe ends with a
        -- verdict counting what answered against what was asked. That count is the point: it is the
        -- list of sources to keep, fix or delete.
        if ImGui.Button('Where are we?', 0, 0) then
            queueProbe('where is V', function()
                local N = require('NCNNatives')
                local aimed = N.LastAimed()
                local lines, why = N.ProbeWhere(aimed and tostring(aimed.eid) or '')
                return lines or { 'probe_where: ' .. tostring(why) }
            end, false)
        end
        help('EVERY location source with a status + a verdict on which ones answered. Aim at an NPC to include it.')
        ImGui.SameLine()
        -- Map-wide, so position does not matter; save progress does: undiscovered pins are not listed.
        if ImGui.Button('Harvest pin names', 0, 0) then
            queueProbe('mappin harvest', function()
                local lines, why = require('NCNNatives').WriteMappinNames()
                return lines or { 'harvest_pin_names: ' .. tostring(why) }
            end, false)
        end
        help('Writes data/mappin_names.json (real place names for map pins). Run from anywhere, on your fullest save.')

        ImGui.Separator()
        -- OUTFIT: what the aimed NPC wears NOW + the pre-built looks it can switch to. Dump is a pure
        -- read (-> console + panel); the switch buttons are a DIRECT route-2 test (NCN.WriteChooseLook),
        -- not yet the LLM action path -- kept here, not in "NPC control", so that section stays
        -- "every button IS the LLM's code path". docs/design/npc-outfit-management.md.
        ImGui.Text('Outfit:')
        ImGui.SameLine()
        if ImGui.Button('Dump outfit', 0, 0) then
            queueProbe('outfit (look-at)', outfitLines, true)
        end
        ImGui.SameLine()
        -- READ V: the same dump pointed at the PLAYER, plus the weapon/aim/ride rows. Answers the
        -- seven questions in reading-v.md §8 that no offline test can ask -- chiefly whether
        -- GetComponents populates on a PlayerPuppet and what EquipmentEx really reports.
        if ImGui.Button('Read V', 0, 0) then
            _pending[#_pending + 1] = function() runProbe('read V', vLines, false) end
        end
        ImGui.SameLine()
        -- DELAYED, because two of the rows CANNOT be reached by pressing a button: opening the CET
        -- overlay releases V's aim, so `aiming at: you` is never true at the moment of the click.
        -- Press, close the overlay, aim at somebody, and it fires while you are still aiming.
        if ImGui.Button('Read V in 6s', 0, 0) then
            print('[NCN] read V: aiming in 6s...')
            require('lib/Cron').After(6.0, function() runProbe('read V (delayed)', vLines, false) end)
        end
        ImGui.SameLine()
        if ImGui.Button('Next look', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                if IsDefined(t) then NCN.WriteCycleLook(t) else print('[NCN] no look-at NPC') end
            end
        end
        -- V's REPUTATION from the DLL: fame tier, the stat sheet, the playstyle tally.
        -- street-cred.md §7 is the action list this button exists to run.
        --
        -- ITS OWN ROW, for the reason spelled out immediately below: this was briefly the 5th item of
        -- the Read V chain, which is the arrangement that has already eaten a click silently in this
        -- exact file. On the one button whose whole purpose is to spend a restart, a click that never
        -- reaches the handler is indistinguishable from a dead native.
        if ImGui.Button('Rep: cred/skills/style', 0, 0) then
            _pending[#_pending + 1] = function() runProbe('V rep', repLines, false) end
        end

        -- Undress/Redress get their OWN row. They used to be the 4th and 5th item of a SameLine
        -- chain, and the logs showed the Redress closure never ran ONCE in any session -- no output,
        -- no error, no 'no look-at NPC' -- while every button before it on that row fired. A click
        -- that never reaches the handler is a layout bug, so stop making the pair share a line.
        ImGui.Text('  ')
        ImGui.SameLine()
        if ImGui.Button('Undress (underwear/naked)', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                -- owner = true: the operator outranks a running pose. Same reason as NCNUndress -- this
                -- button is the recovery for a body stuck undressed, so it must not refuse on that state.
                if IsDefined(t) then NCN.WriteUndress(t, { owner = true })
                else print('[NCN] no look-at NPC') end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Redress', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                -- owner = true: the operator's override, see the Undress button above.
                if IsDefined(t) then NCN.WriteRedress(t, { owner = true })  -- logs route/before/after
                else print('[NCN] no look-at NPC') end
            end
        end
        -- ITS OWN ROW, for the reason spelled out above Undress/Redress: this was appended to THAT
        -- pair's line, making it a 4th item on the chain the comment says not to extend.
        ImGui.Text('  ')
        ImGui.SameLine()
        -- NO BODY, NO VICINITY, meant to work at the MAIN MENU -- which is the premise and the first
        -- thing to check. Reads the archives through the game's own loader, so it answers about
        -- anyone in the cast, not just whoever is in front of V.
        -- THIS NPC's RECORD, both halves at once: what she is holding, and what her record grants.
        -- The gap between the two is the answer -- a record that grants a rifle on a body holding
        -- nothing means she has not drawn it, or cannot.
        if ImGui.Button('Loadout: look-at', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN][loadout] no look-at NPC'); return end
                local CR = require('npc/CombatReadiness')
                local r, why = CR.LoadoutOf(t)
                print('[NCN][loadout] record = ' .. tostring(r.record or '?')
                      .. (why and ('   (' .. tostring(why) .. ')') or ''))
                local live = r.live
                if live then
                    -- Unread is '?', never NONE: NONE is the finding "nothing to run".
                    print(('[NCN][loadout] LIVE  read=%s  weapons=%d  archetype stats: %s')
                          :format(tostring(live.read), #live.weapons,
                                  not live.statsRead and ('? (' .. tostring(live.statsWhy) .. ')')
                                  or (#live.stats > 0 and table.concat(live.stats, ', ') or 'NONE')))
                    for _, w in ipairs(live.weapons) do
                        print('[NCN][loadout]   holding ' .. tostring(w.item) .. '  @' .. tostring(w.slot))
                    end
                end
                local cold = r.cold
                if cold and cold.read then
                    -- Granted here and off in LIVE above is a record write that did not take.
                    print(('[NCN][loadout] COLD  archetype=%s  rarity=%s  archetype stats granted: %s')
                          :format(tostring(cold.archetype or '-'), tostring(cold.rarity or '-'),
                                  cold.archetypeStats == nil and ('? (' .. tostring(cold.archetypeWhy) .. ')')
                                  or (#cold.archetypeStats > 0 and table.concat(cold.archetypeStats, ', ') or 'NONE')))
                    for k, v in pairs(cold.equipment or {}) do
                        print(('[NCN][loadout]   %-20s %s'):format(k, tostring(v)))
                    end
                elseif cold then
                    print('[NCN][loadout] COLD  not read')
                end
            end
        end
        ImGui.SameLine()
        -- One record, cold: what does THIS character get. Reads the _coldRecord box on this row.
        if ImGui.Button('Cold loadout: record', 0, 0) then
            local rid = _coldRecord ~= '' and _coldRecord or 'Character.Panam'
            _pending[#_pending + 1] = function()
                if not _NCN then print('[NCN][cold] NCN natives not resolved'); return end
                if not _NCN.ReadRecordLoadout then
                    print('[NCN][cold] no ReadRecordLoadout wrapper -- Lua is older than the DLL'); return
                end
                local r, why = _NCN.ReadRecordLoadout(rid)
                if not r then print('[NCN][cold] ' .. tostring(why or 'no reason given')); return end
                -- {id, name}: the name is '' when the debug table has no entry, so fall back to the
                -- id rather than printing a blank.
                local function show(e)
                    if type(e) ~= 'table' then return tostring(e) end
                    return (e.name ~= nil and e.name ~= '') and e.name or tostring(e.id)
                end
                local function joined(list)
                    local out = {}
                    for _, e in ipairs(list or {}) do out[#out + 1] = show(e) end
                    return table.concat(out, ', ')
                end
                -- `archetypeRef` exists to separate "this record names no archetype" from "it names
                -- one and the type hop broke". Without reading it both print (none) and the second,
                -- which is our bug, looks like the record's own silence.
                local arch = r.archetype
                if arch == nil or arch == '' then
                    arch = r.archetypeRef and '(unresolved: ' .. show(r.archetypeRef) .. ')' or '(none)'
                end
                print(('[NCN][cold] %s  archetype=%s  body=%s  rarity=%s  armed=%s')
                      :format(rid, tostring(arch),
                              r.bodyClass == nil and '(absent)'
                                  or tostring(r.bodyClass ~= '' and r.bodyClass or '?'),
                              tostring(r.rarity ~= '' and r.rarity or '?'), tostring(r.armed)))
                -- WHAT THE ARCHETYPE DOES. The name alone says nothing -- TechieT3 grants no weapon
                -- at all, only stats and abilities, and that is invisible without this.
                local d = r.archetypeDetail or {}
                for _, st in ipairs(d.stats or {}) do
                    print(('[NCN][cold]   stat %s %s %s%s')
                          :format(tostring(st.stat), tostring(st.modifier), tostring(st.value),
                                  st.named == false and '  (unnamed stat -- id shown)' or ''))
                end
                if #(d.abilities or {}) > 0 then
                    print('[NCN][cold]   abilities: ' .. joined(d.abilities))
                end
                if #(d.patterns or {}) > 0 then
                    print('[NCN][cold]   shooting patterns: ' .. joined(d.patterns))
                end
                -- Every name blank could be a missing table or a broken call; the native says which.
                if r.namesResolve == false then
                    print('[NCN][cold]   (names unavailable -- TDBID.ToStringDEBUG not found)')
                end
                for _, key in ipairs({ 'primary', 'secondary', 'default' }) do
                    for _, it in ipairs(r[key] or {}) do
                        print(('[NCN][cold]   %s grants %s'):format(key, show(it)))
                    end
                    -- A group that holds nothing is not the same as no group at all, and an empty
                    -- list alone cannot tell them apart.
                    local grp = r[key .. 'Group']
                    if grp and #(r[key] or {}) == 0 then
                        print(('[NCN][cold]   %s names group %s -- which grants nothing')
                              :format(key, show(grp)))
                    end
                end
                -- The record's word, not the body's. Said because the two disagree constantly.
                if r.note then print('[NCN][cold] ' .. tostring(r.note)) end
            end
        end
        ImGui.SameLine()
        -- Which archetypes ship and what they carry, measured off the game's records -- so a row of
        -- data/combat_ranks.json is a choice rather than trial and error.
        if ImGui.Button('Archetype survey', 0, 0) then
            _pending[#_pending + 1] = function()
                -- NOT `_NCN and _NCN.X and _NCN.X()`: an `and` chain yields ONE value, so the
                -- wrapper's reason was thrown away and every failure printed the same line.
                if not _NCN then print('[NCN][survey] NCN natives not resolved'); return end
                if not _NCN.ReadRecordSurvey then
                    print('[NCN][survey] no ReadRecordSurvey wrapper -- Lua is older than the DLL'); return
                end
                local r, why = _NCN.ReadRecordSurvey('20')
                if not r then print('[NCN][survey] ' .. tostring(why or 'no reason given')); return end
                -- A SCAN THAT ANSWERED FOR NOBODY is a broken read, not a game without archetypes.
                -- Said first, because every line below it would look reasonable either way.
                local scanned, withArch = tonumber(r.scanned) or 0, tonumber(r.withArchetype) or 0
                if scanned > 0 and withArch == 0 then
                    print(('[NCN][survey] %d records scanned and NOT ONE resolved an archetype'
                           .. ' -- the archetypeData -> type -> enumName chain is broken, not the'
                           .. ' data'):format(scanned))
                end
                -- Over-cap is called out on its own line: below-min is the threshold WE asked for,
                -- over-cap is the survey admitting it did not show us everything.
                local overCap = tonumber(r.droppedOverCap) or 0
                print(('[NCN][survey] %d Character records, %d archetypes (%d below the threshold)%s')
                      :format(tonumber(r.scanned) or 0, #(r.archetypes or {}),
                              tonumber(r.droppedBelowMin) or 0,
                              overCap > 0 and (', %d MORE not shown -- cap hit'):format(overCap) or ''))
                -- THE NATIVE CANNOT DO THIS. TweakDB is keyed by hash and holds no names, so the
                -- survey can only hand back ids -- but the GAME keeps a debug string table, and
                -- ToStringDEBUG reads it. Falls back to the number when the table has no entry,
                -- which is the honest answer rather than a blank.
                -- TWO ARGUMENTS, NOT ONE. CET binds TweakDBID(uint32 hash, uint8 length) and no
                -- uint64 form at all (Scripting.cpp:294), so a packed id has to be split before it
                -- can be handed over -- measured 2026-08-24, when passing the whole number resolved
                -- nothing. TweakDB itself holds no names; ToStringDEBUG reads the game's debug
                -- string table, so a miss there is a real "this build does not know that id".
                local resolved, missed = 0, 0
                local function named(id)
                    local num = tonumber(id) or 0
                    local hash = num % 4294967296
                    local len = math.floor(num / 4294967296) % 256
                    local n
                    pcall(function() n = TDBID.ToStringDEBUG(TweakDBID.new(hash, len)) end)
                    if type(n) == 'string' and n ~= '' then
                        resolved = resolved + 1
                        return n
                    end
                    missed = missed + 1
                    return tostring(id)
                end
                for _, a in ipairs(r.archetypes or {}) do
                    -- ARMED AGAINST RECORDS is the number worth reading: all-unarmed means nobody
                    -- ships a weapon for that style. `bodies` is the CLASS -- person, drone, mech.
                    local bodies = {}
                    for b, n in pairs(a.bodies or {}) do bodies[#bodies + 1] = ('%s x%d'):format(b, n) end
                    table.sort(bodies)
                    print(('[NCN][survey]   %-28s %5d records, %4d armed   [%s]')
                          :format(tostring(a.archetype), tonumber(a.records) or 0,
                                  tonumber(a.armed) or 0, table.concat(bodies, ' ')))
                    for _, e in ipairs(a.equipment or {}) do
                        print(('[NCN][survey]       grants %s  (%s records)')
                              :format(named(e.group), tostring(e.records)))
                    end
                    local shown, total = #(a.equipment or {}), tonumber(a.equipmentTotal) or 0
                    if total > shown then
                        print(('[NCN][survey]       ...and %d more item(s) not shown')
                              :format(total - shown))
                    end
                    if a.examples and #a.examples > 0 then
                        local names = {}
                        for _, id in ipairs(a.examples) do names[#names + 1] = named(id) end
                        print('[NCN][survey]       copy from: ' .. table.concat(names, ', '))
                    end
                end
                -- THE DENOMINATOR AGAIN: all-numeric output could be a broken call or a debug table
                -- that does not carry these ids, and only the ratio tells them apart.
                if resolved + missed > 0 then
                    print(('[NCN][survey] names: %d of %d ids resolved')
                          :format(resolved, resolved + missed))
                end
            end
        end
        ImGui.SameLine()
        -- THE GAME WRITES THE WARDROBE SNAPSHOT the headless tests read: every template the scheduled
        -- cast uses plus every crowd template, through this same cold read, meshes named by RedFS
        -- (npc-selfie.md 2.1a). Minutes in the background; the log carries progress every 20 templates.
        -- The game itself never reads the file -- a selfie asks the loader live.
        if ImGui.Button('Dump wardrobe snapshot', 0, 0) then
            _pending[#_pending + 1] = function()
                local records = {}
                local okS, sched = pcall(function()
                    local f = io.open('data/npc_schedule.json', 'r')
                    if not f then return nil end
                    local raw = f:read('*a'); f:close()
                    return require('lib/json').decode(raw)
                end)
                if okS and type(sched) == 'table' and type(sched.npcs) == 'table' then
                    for k in pairs(sched.npcs) do if type(k) == 'string' then records[#records + 1] = k end end
                    table.sort(records)
                else
                    print('[NCN][wardrobe] data/npc_schedule.json gave no `npcs` ('
                          .. (okS and (sched == nil and 'file not found' or 'unexpected shape') or tostring(sched))
                          .. ') -- dumping crowd templates only')
                end
                local started = _NCN.WardrobeDumpStart(records, true)
                print('[NCN][wardrobe] dump: ' .. tostring(started) .. ' (' .. #records .. ' named record(s) + crowd)')
                if started ~= 'started' then return end
                local Cron = require('lib/Cron')
                local last = ''
                Cron.Every(2.0, function(timer)
                    local st = _NCN.WardrobeDumpStatus()
                    if not st then print('[NCN][wardrobe] no status -- old DLL?'); timer:Halt(); return end
                    local line = ('%s %s/%s templates, %s looks, %s reads, %ss'):format(
                        tostring(st.phase), tostring(st.done), tostring(st.templates), tostring(st.appearances),
                        tostring(st.reads), tostring(st.seconds))
                    if line ~= last then print('[NCN][wardrobe] ' .. line); last = line end
                    if not st.running then
                        print('[NCN][wardrobe] ' .. (st.written and 'snapshot written to data/wardrobe_snapshot.json -- copy it over native/tests/data/wardrobe_snapshot.json'
                                                     or ('dump ended without a file: ' .. tostring(st.error))))
                        timer:Halt()
                    end
                end)
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Cold read', 0, 0) then
            _pending[#_pending + 1] = function()
                local record = _coldRecord
                -- THE HASH, NOT A PATH. EntityTemplatePath() hands back a ResRef, which IS a hash --
                -- the string is not in the running game, so stringifying it and asking the depot for
                -- a file by that name asks for one that does not exist. Bound: "no such record" and
                -- "the call threw" are different answers.
                -- THE RECORD NAME GOES STRAIGHT THROUGH. Resolving it here was tried and cannot
                -- work: `EntityTemplatePath()` hands CET a userdata whose tostring is an address and
                -- whose `.hash` is not exposed -- measured in game 2026-08-22, "neither a .hash nor
                -- digits -- got userdata: 0x01f280db5d68". TweakDB holds the same value as a plain
                -- flat, so the native reads it there. A raw hash is still accepted, for a caller
                -- that already has one.
                print('[NCN][outfit] cold read ' .. record)
                local started = _NCN.OutfitRead(record, '')
                if started ~= 'started' then print('[NCN][outfit] ' .. tostring(started)); return end
                -- (the wardrobe DUMP below drives this same read over the whole cast)

                local Cron = require('lib/Cron')
                local ticks = 0
                Cron.Every(0.5, function(timer)
                    ticks = ticks + 1
                    local r, why = _NCN.OutfitResult()
                    if not r then
                        -- nil WITHOUT a reason is "still working"; with one it will never arrive.
                        if why then print('[NCN][outfit] ' .. why); timer:Halt(); return end
                        if ticks > 40 then
                            print('[NCN][outfit] no answer after 20s -- giving up'); timer:Halt()
                        end
                        return
                    end
                    timer:Halt()
                    print(('[NCN][outfit] %s appearance=%s%s parts=%s (%s in the look, %s in its parts)%s')
                          :format(r.ok and 'OK' or 'FAILED', tostring(r.appearance),
                                  -- Absent means the .app agrees with the template; only the
                                  -- disagreement is worth a line.
                                  r.definition and (' definition=' .. tostring(r.definition)) or '',
                                  tostring(r.count), tostring(r.from_appearance),
                                  tostring(r.from_parts),
                                  r.error and ('  -- ' .. tostring(r.error)) or ''))
                    for _, name in ipairs(r.appearances or {}) do
                        print('[NCN][outfit]   appearance: ' .. tostring(name))
                    end
                    -- CAPPED, like every other bulk print on this panel: print is teed to a FLUSHED
                    -- file write per line, so an unbounded list is a frame-long stall.
                    local shown = 0
                    for _, p in ipairs(r.parts or {}) do
                        shown = shown + 1
                        if shown > 60 then
                            print(('[NCN][outfit]   ...(+%d more)'):format(#r.parts - 60)); break
                        end
                        -- `from` is the PART's path hash, or absent when the component was compiled
                        -- into the appearance itself. It was compared against the literal 'part'
                        -- until the native started carrying the hash -- a marker that could never
                        -- match, hiding the very distinction the native works to preserve.
                        print(('[NCN][outfit]   %s  [%s]%s'):format(tostring(p.name), tostring(p.class),
                              p.from and ('  (part ' .. tostring(p.from) .. ')') or ''))
                    end
                end)
            end
        end
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(200))   -- S(), like every other width here: the window scales, a raw 200 does not
        -- Editable, so this is a tool rather than a one-shot probe frozen into the panel.
        _coldRecord = ImGui.InputText('##cold_record', _coldRecord, 128)
        -- CLOTHES. Route 1 (an Items.* garment into an attachment slot) is GONE from here: it is
        -- measured dead on a crowd NPC and the buttons only invited re-testing it. The evidence is
        -- kept in docs/design/outfit-handoff.md; the scaffolding is not.
        -- WHERE REDFS ACTUALLY IS, without pressing anything. The mount starts on a worker when the
        -- host is built, which is main-menu time -- so by the time this panel opens it has usually
        -- finished, and when it has NOT every button below answers "still mounting" with no way to
        -- see how far along it is or whether it will ever finish.
        --
        -- ABOVE the button row, not inside it: the rows below are paired with SameLine, and a
        -- multi-line status dropped between two buttons pairs the second one with the last line of
        -- text instead of the first button.
        --
        -- DRAW RENDERS A CACHED STRING AND NOTHING ELSE. The first cut called the native from here,
        -- once a second -- and Draw is the RENDER thread, where an RTTI call is the one thing this
        -- panel must never do. Every other native on this tab queues to `_pending`, drained on
        -- onUpdate; so does this. A read that only refreshes while the tab is open costs nothing when
        -- it is not.
        -- READ, NOT QUEUED. This used to put the status on `_pending` -- the ACTIONS queue -- with its
        -- own timer, its own in-flight flag and its own staleness expiry, all re-implementing what
        -- Bridge's sampler already does for every other live value. It also never answered at the
        -- main menu, where the cache build actually runs: the queue is drained under init.lua's
        -- session gate, which is shut for that whole window. Bridge.IdleTick samples it instead.
        for line in tostring(_live.redfs or 'reading...'):gmatch('[^\n]+') do
            ImGui.TextWrapped('  ' .. line)
        end

        ImGui.Text('  ')
        ImGui.SameLine()
        if ImGui.Button('Wear variant (_ncn*_dress)', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                NCNWearVariant(t)
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Dress LIVE (mesh swap)', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                NCNDressLive(t)
            end
        end
        ImGui.SameLine()
        -- REDFS: read the player's own .archive depot. Answers the two questions that cost a day --
        -- what mesh is this body (a hash no shipped table names), and where do its chunks SIT (the
        -- per-chunk boxes that make "hide the chest" a query instead of guessed region indices).
        -- Off unless the DLL was built with -DENABLE_REDFS=ON; then it says so rather than going quiet.
        if ImGui.Button('RedFS: this body', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                local comps
                pcall(function() comps = t:GetComponents() end)
                for _, c in ipairs(comps or {}) do
                    local nm, hash = '', ''
                    pcall(function() nm = NameToString(c.name) end)
                    if nm:lower():match('^t0_') then
                        pcall(function() hash = tostring(c.mesh.hash):gsub('ULL$', '') end)
                        local path = _NCN and _NCN.MeshPathFromHash(hash) or ""
                        print(('[NCN][redfs] body %s hash=%s'):format(nm, hash))
                        print(('[NCN][redfs]   path   = %s'):format(path ~= '' and path or 'NOT BUILT IN'))
                        if path ~= '' then
                            print(('[NCN][redfs]   exists = %s'):format(_NCN.ResourceExists(hash)))
                            print('[NCN][redfs] ' .. _NCN.MeshInfo(hash))
                        end
                        return
                    end
                end
                print('[NCN][redfs] no t0_ body component on this NPC')
            end
        end
        ImGui.SameLine()
        -- Which BODIES this install offers, and which .archive won. Two mods shipping the same body
        -- path is not two choices: the depot keeps one and the loser is unreachable until load order
        -- changes. Bodies at different paths are all live swap targets.
        if ImGui.Button('RedFS: bodies here', 0, 0) then
            _pending[#_pending + 1] = function()
                if not (_NCN and _NCN.BodyScan) then print('[NCN][redfs] BodyScan native missing'); return end
                local started = _NCN.BodyScan(_bodyScanFilter or '')
                print('[NCN][redfs] body scan: ' .. started)
                if started ~= 'started' then return end
                -- The scan is on a worker thread, so poll rather than block: a heavy load order is
                -- 143k files and the game must keep running while it works.
                local Cron = require('lib/Cron')
                local said = ''
                Cron.Every(1.0, function(timer)
                    local report = _NCN.BodyScanResult()
                    if report ~= '' then
                        print('[NCN][redfs] ' .. report)
                        timer:Halt()
                        return
                    end
                    local p = _NCN.BodyScanProgress()
                    if p ~= said then print('[NCN][redfs]   ' .. p); said = p end
                end)
            end
        end
        ImGui.SameLine()
        -- Narrows the scan by archive-path substring. Empty means archive\pc\mod\, which on a heavy
        -- load order is 2,968 archives -- type e.g. "hyst" or "curvy" to scan one mod's worth.
        ImGui.SetNextItemWidth(140)
        _bodyScanFilter = ImGui.InputText('##bodyscan_filter', _bodyScanFilter, 128)

        -- THE MASK PROBE GETS ITS OWN LINES. It used to hang off the end of the RedFS row, which was
        -- unreadably long AND put a button in the 4th+ slot of a SameLine chain -- measured never
        -- reaching its handler (the Undress/Redress note above).
        ImGui.Text('Mask:')
        ImGui.SameLine()
        -- WHICH tier-0 the region work acts on. A doll carries her body AND a
        -- `t0_006_wa_doll__cyberware` overlay, and the overlay is what survives an undress -- Strip
        -- excludes cyberware by rule, so the covers on it are nobody's to remove today.
        if ImGui.Button('t0 target +1', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                NCNMaskTarget(t)
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Solo chunk +1', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                NCNMaskProbe(t, 1, true)
            end
        end
        help('"t0 target" picks the component; "Solo" shows ONE chunk of it and hides the rest. The')
        help('  chunk count comes from the mesh -- 6 on a doll shell, 52 on 8ug8ear -- never assumed.')

        ImGui.Text('Hide chunks:')
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(120))
        _maskRegions = ImGui.InputText('##mask_regions', _maskRegions, 64)
        ImGui.SameLine()
        if ImGui.Button('Apply##mask', 0, 0) then
            -- Parsed HERE, not in the probe: the panel owns the text and the probe owns the mask.
            -- Any separator the user types works; an empty box is a restore, not a refusal.
            local want = {}
            for d in tostring(_maskRegions or ''):gmatch('%d+') do want[#want + 1] = tonumber(d) end
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                NCNMaskProbe(t, 0, false, want)
            end
        end
        help('Hides exactly the chunks listed -- the numbering NCN_MeshInfo prints. A chunk is ONE LOD')
        help('  of one region, so name every LOD or it comes back at range. Empty = restore.')
        help('  Undress first. Those numbers plus the printed meshHash are what a cover rule needs.')
        -- DRESS FROM THE DEPOT. The whole route on one row: NCN_MeshFind globs the path dictionary,
        -- the body-type filter drops every cut that is not hers (the one thing that decides whether
        -- it renders clean), and NCNDressOutfit hides the old outfit before placing the new pieces.
        -- The pattern is editable because "what makes a look" is taste, not something to hardcode.
        ImGui.Text('Dress:')
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(300))
        _dressPattern = ImGui.InputText('##dress_pattern', _dressPattern, 256)
        ImGui.SameLine()
        if ImGui.Button('Find##dress', 0, 0) then
            local pat = _dressPattern or ''
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                local found, body, total = NCNFindGarments(t, pat, 8)
                _dressFound = found
                print(('[NCN][dress] body=%s  %d of %d match(es) fit her cut')
                      :format(body ~= '' and body or '?', #found, total))
                for _, p in ipairs(found) do print('  ' .. p) end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Wear these', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                if #_dressFound == 0 then print('[NCN][dress] press Find first'); return end
                NCNDressOutfit(t, _dressFound)
            end
        end
        help('Find: search the depot for garments and keep only the ones cut for THIS NPC\'s body.')
        help('Wear these: hide her current outfit, then put the found garments on. Live -- a save reverts it.')
        for _, p in ipairs(_dressFound) do ImGui.Text('  ' .. p) end

        -- DRESS FOR AN OCCASION. The categories come from data/outfit_categories.json, so the list
        -- here is whatever that file defines -- no category names hardcoded in the UI.
        ImGui.Text('For:')
        ImGui.SameLine()
        if #_outfitCatNames == 0 then _outfitCatNames = NCNOutfitCategories() end
        if #_outfitCatNames > 0 then
            ImGui.SetNextItemWidth(S(150))
            local ci = ImGui.Combo('##outfit_cat', _outfitCatIdx - 1, _outfitCatNames, #_outfitCatNames)
            if type(ci) == 'number' then _outfitCatIdx = ci + 1 end
            ImGui.SameLine()
            if ImGui.Button('Dress for it', 0, 0) then
                local want = _outfitCatNames[_outfitCatIdx]
                _pending[#_pending + 1] = function()
                    local t = _Bodies and _Bodies.LastAimed
                              and _Bodies.LastAimed()
                    if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                    NCNDressCategory(t, want)
                end
            end
        else
            ImGui.SameLine()
            ImGui.Text('(data/outfit_categories.json not loaded)')
        end
        help('Occasion, not faction: street / night_out / business / work / home / beach.')
        help('  beach is one piece and home has no shoes -- both on purpose. Edit the json to retune.')

        -- ACCESSORIES, on their own row and their own verb. Toggling a component she already carries
        -- is the cheapest operation here -- no path, no depot, reversible -- which is what makes
        -- "glasses on outside, off indoors" a trigger rather than a wardrobe change.
        ImGui.Text('Worn:')
        ImGui.SameLine()
        if ImGui.Button('List accessories', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                local acc, accWhy = NCN.ReadAccessories(t)
                if not acc then print('[NCN][acc] ' .. tostring(accWhy)); return end
                if #acc == 0 then print('[NCN][acc] no eyewear / jewellery / headwear on this NPC'); return end
                for _, a in ipairs(acc) do
                    print(('[NCN][acc] %-34s %-9s %s'):format(a.name, a.kind,
                          a.enabled and 'WORN' or 'off'))
                end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Shades on', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if IsDefined(t) then NCNAccessory(t, 'eyewear', true) else print('[NCN] no look-at NPC') end
            end
        end
        ImGui.SameLine()
        -- Makeup comes off; freckles and scars do not. They are read and reported, never toggled --
        -- washing your face is a thing you do, having a scar is not.
        if ImGui.Button('Wash face', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if IsDefined(t) then NCNAccessory(t, 'makeup', false) else print('[NCN] no look-at NPC') end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Shades off', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if IsDefined(t) then NCNAccessory(t, 'eyewear', false) else print('[NCN] no look-at NPC') end
            end
        end
        help('Accessories are never touched by dressing -- only by these. On/off is a component toggle,')
        help('  so it is reversible and needs no mesh path. "owns none" and "not wearing" are told apart.')

        -- SWAP THE BODY (NCNSwapBody). Its OWN row, deliberately: a click on the 4th+ item of a
        -- SameLine chain was measured never reaching its handler (see the Undress/Redress note above),
        -- and a swap that silently does nothing is indistinguishable from one the engine refused.
        ImGui.Text('Body:')
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(360))
        _bodyMeshPath = ImGui.InputText('##body_mesh_path', _bodyMeshPath, 512)
        ImGui.SameLine()
        if ImGui.Button('Swap body', 0, 0) then
            local want = _bodyMeshPath or ''
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed
                          and _Bodies.LastAimed()
                if not IsDefined(t) then print('[NCN] no look-at NPC'); return end
                NCNSwapBody(t, want ~= '' and want or nil)
            end
        end
        help('Re-meshes the t0_ BODY component (Dress LIVE re-meshes a garment; this is its sibling).')
        help('Empty box = a vanilla full-body default. To copy someone else\'s body: aim at them, press')
        help('  "RedFS: this body", paste the path it prints. Live only -- streaming or a save reverts it.')

        ImGui.SetNextItemWidth(S(220))
        _outfitName = ImGui.InputText('##outfit_name', _outfitName, 128)
        ImGui.SameLine()
        if ImGui.Button('Apply name', 0, 0) then
            local want = _outfitName or ''
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                if IsDefined(t) and want ~= '' then
                    if NCN.WriteChooseLook(t, want, false) then print('[NCN][outfit] -> ' .. want) end
                else
                    print('[NCN] no look-at NPC or empty name')
                end
            end
        end
        -- The GUARDED emergent API (ChangeOutfit + CanChangeFreely) and the co-save-ready intent
        -- store (Reapply). Not wired to the LLM -- these buttons are how you exercise the API.
        if ImGui.Button('Can change?', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                if IsDefined(t) then
                    local ok, why = NCN.ReadMayChangeOutfit(t, {})
                    print('[NCN][outfit] CanChangeFreely -> ' .. tostring(ok) .. '  (' .. tostring(why) .. ')')
                else print('[NCN] no look-at NPC') end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Change->' .. (_outfitName ~= '' and _outfitName or 'relaxed'), 0, 0) then
            local want = _outfitName ~= '' and _outfitName or 'relaxed'
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                if IsDefined(t) then
                    local nm, why = NCN.WriteOutfit(t, want, { force = true })
                    print('[NCN][outfit] ChangeOutfit("' .. want .. '") -> ' .. ((nm or '') ~= '' and nm or '(none)') .. '  (' .. tostring(why) .. ')')
                else print('[NCN] no look-at NPC') end
            end
        end
        ImGui.SameLine()
        -- Was "Reapply intent", over a store this mod no longer has. A promoted NPC's look IS her
        -- persisted appearance now, so what is worth seeing is what she is filed as -- the thing
        -- Rehydrate will spawn.
        if ImGui.Button('Filed look', 0, 0) then
            _pending[#_pending + 1] = function()
                local t = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                if IsDefined(t) then
                    local id       = (require('NCNNatives').NpcIdOf(t))
                    local row      = (id ~= '') and require('NCNNatives').CarriedPerson(id) or nil
                    -- THREE ANSWERS, not two. `row and row.appearance ~= '' and row.appearance` folds
                    -- a nil appearance into "not carried", so a carried NPC with nothing filed yet
                    -- read as a stranger -- the `and/or cannot carry a falsy value` trap.
                    local filed = row and row.appearance or ''
                    local says = '(not carried -- her look is session-only)'
                    if row then
                        says = (filed ~= '') and filed or '(carried, but no look filed yet)'
                    end
                    print(('[NCN][outfit] %s filed as %s'):format(
                        id ~= '' and id or '(unresolved)', says))
                else print('[NCN] no look-at NPC') end
            end
        end
        help('Dump: current garments + the pre-built appearances this NPC can switch to (async -- press twice).')
        help('Next/Underwear/Apply: direct appearance swap (route 2). Underwear/Naked only works if authored.')
        help('Can change?/Change/Reapply: the GUARDED emergent API. Change uses the name box as a CATEGORY (relaxed/formal/...) or intent, force-applies + records intent; Reapply re-applies it.')
        for _, l in ipairs(_outfit) do ImGui.Text(l) end
    end
end
function Probes.DrawQuestFacts()

    if section('Probes: story & quest facts',
               'Where does story progression come from, and is it readable at an affordable cost?') then
        if ImGui.Button('Story facts (live)', 0, 0) and _NCN then
            _pending[#_pending + 1] = function()
                local r, why = _NCN.LogStorySnapshot()
                print('[NCN][facts] ' .. (r and (r.set .. ' of ' .. r.n .. ' set, ' .. r.unreadable
                      .. ' unreadable -- the list is in the brain log') or ('snapshot failed: ' .. tostring(why))))
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Reload world_state', 0, 0) and _NCN then
            _pending[#_pending + 1] = function()
                print('[NCN][facts] world_state.json: ' .. #(_NCN.StoryFacts() or {}) .. ' facts referenced (native re-read)')
            end
        end
        help('StorySnap: every fact world_state.json depends on, with its LIVE value. A fact reading 0')
        help('  on a save where the beat definitely happened is a WRONG NAME, not a wrong rule -- and this')
        help('  is the only way to tell (the offline catalog proves a fact EXISTS, never that it FIRES).')
        help('StoryReload: re-read world_state.json without a mod reload (authoring loop).')

        ImGui.Separator()
        if ImGui.Button('Watch fact writes', 0, 0) and _factHook then
            _pending[#_pending + 1] = function()
                if _NCN and _NCN.DumpType then
                    for _, ty in ipairs({ 'QuestsSystem', 'questQuestsSystem', 'gameQuestsSystem' }) do
                        local okd, dump = pcall(_NCN.DumpType, ty)
                        if okd and dump and dump ~= '' then
                            print('[NCN][facthook] == DumpType(' .. ty .. ') ==')
                            print(dump)
                        end
                    end
                end
                _factHook()
            end
        end
        ImGui.SameLine()
        -- HARVEST *AND ARM*. This poll used to be armed at session activate for every player -- 62
        -- GetFact calls at 4 Hz, all session, for a closed investigation. It starts here now.
        if ImGui.Button('Watch mq055 facts', 0, 0) and _factWatch then
            _pending[#_pending + 1] = function() _factWatch() end
        end
        ImGui.SameLine()
        if ImGui.Button('Stop watching', 0, 0) and _factWatchStop then
            _pending[#_pending + 1] = function() _factWatchStop() end
        end
        ImGui.SameLine()
        if ImGui.Button('Fact read speed', 0, 0) and _factBench then
            _pending[#_pending + 1] = function() _factBench() end
        end
        ImGui.SameLine()
        if ImGui.Button('Reminder timer', 0, 0) and _reminderProbe then
            _pending[#_pending + 1] = function() _reminderProbe() end
        end
        help('FactHook: OBSERVE the game setting facts, instead of knowing in advance which to poll.')
        help('  If it stays silent while facts demonstrably change, they are set in native code and')
        help('  the route is dead -- which is exactly what one run tells you.')
        help('FactWatch: harvest mq055 scene facts + baseline, ARM the 4 Hz poll, and watch for the')
        help('  nag transition. Not armed at startup -- 62 facts x 4 Hz all session is not a default.')
        help('FactBench: 500 REAL GetFact calls, timed live. mq055 = 425 facts, the worst realistic case.')
        help('RemProbe: the scene reminder-timer probe. See [[scene-reminder-suppression]].')
    end
end

Probes.PoiNearPos = PoiNearPos
Probes.clusterPois = clusterPois

-- =========================================================================================
-- ITEM TRANSFER. Four presses, one per direction the buy/sell routine needs
-- (docs/design/planned-routines.md S1). These WRITE -- a gun appears, eddies move -- which is why
-- they sit in their own section rather than beside the read-only vendor catalog probe.
-- =========================================================================================
function Probes.DrawItemTransfer()
    if section('Probes: item transfer',
               'Can an item move between two bodies, and which way? These ACT -- they give and take.') then
        local function queueProbe(title, fn, needNpc)
            _pending[#_pending + 1] = function() runProbe(title, fn, needNpc) end
        end

        if ImGui.Button('Give V -> NPC', 0, 0) then
            queueProbe('item: give V -> NPC', ItemProbes.ProbeGiveToNpc, true)
        end
        ImGui.SameLine()
        if ImGui.Button('Give NPC -> party', 0, 0) then
            queueProbe('item: give NPC -> party member', ItemProbes.ProbeGiveNpcToParty, true)
        end
        ImGui.SameLine()
        if ImGui.Button('Sell V -> NPC', 0, 0) then
            queueProbe('item: sell V -> NPC', ItemProbes.ProbeSellToNpc, true)
        end
        ImGui.SameLine()
        if ImGui.Button('Transfer NPC -> V', 0, 0) then
            queueProbe('item: transfer NPC -> V', ItemProbes.ProbeTransferNpcToPlayer, true)
        end
        ImGui.SameLine()
        -- The only read-only button here, and the one that says whether the other four LANDED: a
        -- per-id quantity can only confirm the thing we went looking for.
        if ImGui.Button('List inventories', 0, 0) then
            queueProbe('item: list inventories', ItemProbes.ProbeListInventory, true)
        end
        -- THE WEAPON PRESSES (npc-weapon-handoff.md S8). Each one draws, then reads the hand again
        -- 2.5 s later into the same log -- the delayed block is the verdict.
        if ImGui.Button('Copy group + draw', 0, 0) then
            queueProbe('item: copy group + draw', ItemProbes.ProbeGroupCopyDraw, true)
        end
        ImGui.SameLine()
        if ImGui.Button('Give then draw', 0, 0) then
            queueProbe('item: give then draw', ItemProbes.ProbeGiveThenDraw, true)
        end
        ImGui.SameLine()
        if ImGui.Button('Own group + draw', 0, 0) then
            queueProbe('item: own group + draw', ItemProbes.ProbeStageOwnGroup, true)
        end
        ImGui.SameLine()
        if ImGui.Button('Cast entries + draw', 0, 0) then
            queueProbe('item: cast entries + draw', ItemProbes.ProbeCastEntries, true)
        end
        ImGui.SameLine()
        if ImGui.Button('Restore cast', 0, 0) then
            queueProbe('item: restore cast entries', ItemProbes.ProbeRestoreCast, false)
        end
        ImGui.SameLine()
        -- Press 4b: does V's gun -- tier, level AND parts -- come back off a copy minted from
        -- Armory's clone of its record. Parts ride the record (npc-equipment-panel.md §4); nothing
        -- is installed on the NPC's instance, which is what took the game down on 2026-09-08.
        if ImGui.Button('Recipe round-trip', 0, 0) then
            queueProbe('item: recipe round-trip', ItemProbes.ProbeRecipe, true)
        end
        -- PHASE 0 OF THE INVENTORY SCREEN (npc-equipment-panel.md S6): a code-built popup with the
        -- cursor on, a weapon card and a stack card off V, the quantity picker, the bare tooltip.
        if ImGui.Button('Inventory cards (popup)', 0, 0) then
            queueProbe('inventory: cards in a popup', InventoryProbes.ProbeCards, false)
        end
        help('Inventory cards: a popup with a weapon card and a stack card off V. Hover each (tooltip),')
        help('click the stack (quantity picker), Esc closes. Every event the popup saw lands as [reds].')
        help(('Item: %s   Sale price: %d eddies.'):format(
            ItemProbes.ITEM or require('npc/CombatReadiness').DEFAULT_WEAPON, ItemProbes.PRICE))
        help('Weapon presses, in order: "Copy group + draw" on a PROMOTED body (a Chao appearing in')
        help('hand = a standing body re-read its group); "Give then draw" (count must stay +0);')
        help('"Own group + draw" (our group, the probe item); "Cast entries + draw" on Panam/Judy,')
        help('then "Restore cast" before you leave -- it rewrote the SHIPPED record for the session.')
        help('All four aim at the LOOK-AT NPC. "NPC -> party" needs a summoned member as well, and')
        help('takes the aimed body as the source -- so aim at somebody who is NOT the member.')
        help('Read the deltas, not the bool: GiveItem returns true on a puppet that never took it.')
        help('List inventories: read-only, dumps what V and the NPC actually hold -- the check that')
        help('says whether the other four landed anywhere, rather than only where we looked.')
        help('Output goes to the console and data/probe.log.')
    end
end

function Probes.Init(d)
    _NCN, _Bodies, _factBench, _factHook, _factWatch, _factWatchStop, _json, _reminderProbe = d.NCN, require('identity/Bodies'), d.factBench, d.factHook, d.factWatch, d.factWatchStop, d.json, d.reminderProbe
end

return Probes
