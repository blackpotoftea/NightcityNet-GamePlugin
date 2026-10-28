--[[
npc/Destination.lua -- turn a NAMED place into somewhere to walk to.

A routine's goal rides on the cursor as `{key, label, x, y, z}` (npc-routines.md, "A routine carries
a GOAL"). This is the only thing that mints one. A template names a KIND of place -- "home", "a bar"
-- and never coordinates, so somebody has to do the resolving, once, where the answer can be tested.

BOTH HALVES OR NEITHER. `label` is prose for a prompt ("her flat in Kabuki"); x/y/z are for the
locator. Callers must never assemble the prose themselves: the rung ordering that makes an address
readable lives in AddressProse one layer down, and a caller stitching `street .. ", " .. district`
is a second copy of a rule whose failure looks like success.

A REFUSAL NAMES THE FORM. "no destination" for a typo'd key, a missing profile and an unbuilt POI
index are three different problems with three different fixes, and collapsing them makes the one
that matters unfindable. Nothing here ever returns (0,0,0) -- an origin is a real place in Night
City and a body sent there has gone somewhere, wrongly, rather than nowhere.
]]

local NCN = require('NCNNatives')

local Destination = {}

local D = {}

--- Injected: `playerPos()` and `situationOf(npcId)`. init.lua wires both.
function Destination.Init(deps) D = deps or {} end

--- How far to look for a POI kind. Generous: this is a place to GO, not a place to notice, and a
--- bar four hundred metres away is still a bar you would walk to.
local POI_RADIUS_M = 1200.0

--- Pull {x,y,z} off an address record. Absent `hasZ` is the honest case -- the bake has street-grain
--- positions and not every one carries a height.
local function addrPoint(addr)
    if type(addr) ~= 'table' then return nil end
    local x, y = tonumber(addr.x), tonumber(addr.y)
    if not x or not y then return nil end
    -- THE ORIGIN IS NOT A PLACE, and this file's header promises never to return it. An `Address`
    -- that failed to resolve serialises as {0,0,0} rather than as absent, so without this a body
    -- would be walked to the map origin -- somewhere WRONGLY rather than nowhere, which is the
    -- harder failure to notice. Nothing in Night City is at 0,0.
    if math.abs(x) < 0.01 and math.abs(y) < 0.01 then return nil end
    -- `hasZ` false means the bake had no height for this row, not that the height is zero. Kept as
    -- a flag rather than folded into z, because a caller placing a body cares which it is.
    return { x = x, y = y, z = tonumber(addr.z) or 0.0,
             hasZ = (addr.hasZ ~= false) and (tonumber(addr.z) ~= nil) or false }
end

--- `home` / `work` come off the stored persona sheet, which already holds full address records
--- INCLUDING coordinates (npc-home-and-work.md, shipped 2026-08-04).
local function fromSituation(npcId, which)
    if not D.situationOf then return nil, 'no situation reader wired' end
    -- ONE pcall, NOT TWO. NCN.SituationGet already pcalls internally and cannot throw, so an outer
    -- one here was dead code -- and worse, it collapsed five different causes (missing native, throw,
    -- decode failure, no sheet, bad npcId) into one nil that this function then reported as the
    -- single most specific of them. The wrapper's nil means "no sheet OR we could not ask", and that
    -- is what this says.
    local sit = D.situationOf(npcId)
    if type(sit) ~= 'table' then
        return nil, ('nothing is known about %s (no synthesised sheet, or the store could not be '
                     .. 'asked), so no %s to go to'):format(npcId, which)
    end
    local row = sit[which]
    if type(row) ~= 'table' then
        return nil, ('%s has no %s on their sheet'):format(npcId, which)
    end
    -- The address record is nested under `addr`; the prose lives on it.
    local addr = type(row.addr) == 'table' and row.addr or row
    local p = addrPoint(addr)
    if not p then
        -- A SHEET WITHOUT COORDINATES IS NOT A SHEET WITHOUT A PLACE. They have an address in prose
        -- and we cannot walk to it, which is a bake problem and reads nothing like a missing sheet.
        return nil, ('%s knows their %s ("%s") but it has no coordinates')
                    :format(npcId, which, tostring(addr.prose or row.prose or 'somewhere'))
    end
    p.key   = which
    p.label = tostring(addr.prose or row.prose or which)
    return p
end

--- ADDRESS PROSE ALREADY CARRIES ITS OWN PREPOSITION, SOMETIMES. AddressProse has four shapes and
--- only two of them lead with one:
---
---     "Kennedy Avenue & Palm View Street, in Little China"   a crossing -- bare
---     "off Eurus Street, in Little China"                    a street   -- has one
---     "out at <area>"                                        an area    -- has one
---     "Little China"                                         a district -- bare
---
--- So prefixing unconditionally produced "a bar near off Eurus Street", measured in game.
--- AddressIndex.cpp:379 hit the same wall from the other side -- it prefixes "around" because the
--- bare junction "reads right after 'you are at' and ungrammatically after 'you live'".
local LEADS_WITH = { off = true, out = true, around = true, ['in'] = true, near = true, at = true, on = true }

local function joinPlace(prose)
    local first = tostring(prose):match('^(%a+)')
    if first and LEADS_WITH[first:lower()] then return prose end
    return 'near ' .. prose
end

--- `poi:<kind>` -- the nearest place of that kind. The POI grid is the destination source
--- virtual-companion-day.md §3 settled on: "goals become data, not code".
---
--- NEAREST TO THEM IF WE KNOW WHERE THEY ARE, else to V. A bar is only a sensible destination
--- relative to somebody; searching from the origin would send everyone to the same one.
--- ASK FOR MANY, PREFER A NAMED ONE. Natives_World.cpp's own header is the rule: `src` is "mappin"
--- or "world", a mappin row is the game's curated POI so its `label` is a real name ("Lizzie's
--- Bar"), and a world row is set dressing off the sector dump whose label is a CATEGORY -- 2,238
--- "bar" rows are barstools across maybe a dozen actual bars. Nearest-first does NOT rank one above
--- the other, so asking for a single row cannot prefer the named one; it has to be asked for and
--- chosen here.
local POI_ROWS = 24

local function fromPoi(kind, near)
    local from = near or (D.playerPos and D.playerPos())
    if type(from) ~= 'table' then return nil, 'no position to search a poi from' end
    -- ASK FOR THE PREMISES FIRST. Filtering in the native, not here: the cap is applied after a
    -- nearest-first sort, so a mixed query spends all 24 rows on set dressing -- measured from V's
    -- flat, the first NAMED bar ranks 49th of 1,166 and the first named food place 97th of 264.
    -- Over-fetching instead would mean a thousand rows of JSON to keep a dozen.
    local rows = NCN.PoiNear(from.x, from.y, from.z, POI_RADIUS_M, POI_ROWS, kind, true)
    -- NOTHING NAMED WITHIN REACH is ordinary, not a failure: whole districts have no map-pinned
    -- premises of a given kind. Fall back to the unfiltered query, which still yields a POSITION to
    -- walk to -- the label just becomes an address instead of a name, below.
    if type(rows) == 'table' and #rows == 0 then
        rows = NCN.PoiNear(from.x, from.y, from.z, POI_RADIUS_M, POI_ROWS, kind)
    end
    -- NIL IS NOT EMPTY. No index (unbaked, or an old DLL) and "looked, found none" are different
    -- problems -- one is a build step, the other is where they are standing.
    if type(rows) ~= 'table' then
        return nil, ('the poi index answered nothing for "%s" -- it may not be baked'):format(kind)
    end
    if #rows == 0 then
        return nil, ('no "%s" within %.0fm of them'):format(kind, POI_RADIUS_M)
    end

    -- Nearest overall, and the nearest NAMED one. Rows are already distance-ordered.
    local first, named = nil, nil
    for _, r in ipairs(rows) do
        if addrPoint(r) then
            first = first or r
            if named == nil and tostring(r.src) == 'mappin'
               and type(r.label) == 'string' and r.label ~= '' then named = r end
        end
    end
    local r = named or first
    if not r then return nil, ('every "%s" nearby has no position'):format(kind) end

    local p = addrPoint(r)
    p.key = 'poi:' .. kind

    -- A world row's label is the CATEGORY, so using it would render "on their way to bar" while
    -- claiming to be a name.
    if named then p.label = tostring(r.label); return p end

    -- NO NAME? SAY WHERE IT IS. Measured in game: `poi:bar` rendered as "on their way to bar",
    -- which is honest and useless. MapPin coverage is "a floor and never a total" by PoiGrid.h's own
    -- account -- harvested from a running save -- so an unnamed POI is the ordinary case, not an
    -- edge one, and the kind alone would be what most trips say.
    --
    -- The same reverse-geocode `home` already reads, so a destination without a name still gets the
    -- street it is on. `prose` is the only field safe to put in a prompt (AddressProse owns the rung
    -- ordering); assembling it here would be a second copy of that rule.
    if D.addressAt then
        local okA, a = pcall(D.addressAt, p.x, p.y, p.z)
        if okA and type(a) == 'table' and type(a.prose) == 'string' and a.prose ~= '' then
            p.label = ('a %s %s'):format(kind, joinPlace(a.prose))
            return p
        end
    end
    -- Nothing could name it. The kind is a poor label but never a false one.
    p.label = kind
    return p
end

--- `npc:<key>` -- wherever somebody else is. Going to a PERSON is as ordinary a destination as going
--- to a place: meeting, visiting, following someone home.
---
--- THE FIX IS A MOMENT, NOT A PLACE, and that is the difference from home or a bar. `src` says how
--- we know: `live` is a body somebody can see, `last_seen` is where they were when we lost them, and
--- `virtual` is a point interpolated along a journey -- which means the goal is a snapshot of a
--- MOVING target, and by the time the traveller arrives the other person will have gone on. That is
--- the honest behaviour (it is what walking to where you last saw somebody does), but it must be
--- visible: the src rides along so a caller re-aiming a chase has something to test.
---
--- A `schedule` fix is where they are SUPPOSED to be, which nobody has looked at. Good enough to
--- walk towards and worth saying so in the label.
local function fromNpc(key)
    if key == '' then return nil, 'no npc named' end
    if not D.locate then return nil, 'no locator wired' end
    local ok, fix = pcall(D.locate, key)
    if not ok then return nil, 'the locator read failed: ' .. tostring(fix) end
    if type(fix) ~= 'table' then
        return nil, ('nobody knows where %s is'):format(key)
    end
    local p = addrPoint(fix)
    if not p then return nil, ('the fix for %s has no position'):format(key) end
    p.key = 'npc:' .. key
    p.src = tostring(fix.src or 'unknown')
    -- Their NAME, because "npc:anon_10002718" in a prompt is an internal id in front of the model.
    --
    -- BOTH RETURNS BOUND. `select(2, pcall(f))` hands back the ERROR MESSAGE when f throws, and an
    -- error message is a string -- so a type check alone would happily label somebody
    -- "Names.lua:317: attempt to index a nil value".
    p.label = key
    if D.nameOf then
        local okN, name = pcall(D.nameOf, key)
        if okN and type(name) == 'string' and name ~= '' then p.label = name end
    end
    return p
end

-- Forward-declared: Resolve calls it, and it is defined below so the two read in the order they
-- matter -- the stamping rule first, the form list second.
local resolveWhere

--- RESOLVE A NAMED PLACE. Returns a goal table, or nil and a reason a person could act on.
---
--- `where` forms:
---   "V"            the player, right now
---   "home"/"work"  off their persona sheet
---   "poi:<kind>"   the nearest of that kind ("poi:bar")
---   "npc:<key>"    wherever somebody else is -- a MOMENT, not a place; `src` says how we know
---   {x=,y=,z=}     a literal point -- FROM CODE ONLY. A template that held coordinates would be
---                  authoring the world's layout into a behaviour file.
---@param npcId string
---@param where string|table
---@param near table|nil  their position, for the poi search; V's is the fallback
---@return table|nil goal, string|nil why
function Destination.Resolve(npcId, where, near)
    local goal, why = resolveWhere(npcId, where, near)
    if not goal then return nil, why end

    -- WHAT HAPPENS WHEN THEY GET THERE. This is the link that makes `travel -> arrival` a chain
    -- rather than two units that merely exist: RoutineTravel reads `goal.arrive` and nothing ever
    -- set it, so every journey ended with a dot sitting on its destination and no line saying why.
    --
    -- STAMPED HERE because this is the ONE place a goal is minted. The alternatives were five return
    -- sites or one per firing site -- and a firing site that forgot would fail exactly this
    -- silently. A caller who wants a dot to STAY a dot sets `arrive = false` afterwards.
    --
    -- NOT FOR V, which never reaches the virtual trip: RoutineTravel hands a V-destination to
    -- npc/Arrive, which materialises them itself. A promise here would be a second claim on one event.
    if goal.key ~= 'V' and goal.arrive == nil then goal.arrive = 'arrival' end
    return goal
end

--- The form-by-form half, so `Resolve` has one place to stamp what every goal needs.
function resolveWhere(npcId, where, near)
    if type(where) == 'table' then
        local p = addrPoint(where)
        if not p then return nil, 'that literal destination has no x/y' end
        p.key   = tostring(where.key or 'point')
        p.label = tostring(where.label or 'a place')
        -- CARRIED, not rebuilt. This branch mints a FRESH table from x/y/z, so anything the caller
        -- put on theirs is dropped unless copied -- and `arrive = false` dropped here reads as "no
        -- opinion" one line later and gets stamped back to 'arrival', which is the opposite request.
        --
        -- `mode` for the same reason: RoutineTravel reads goal.mode to pick foot or car, so a literal
        -- goal asking for a car silently walked. Both are LATENT until something passes a table, and
        -- that is exactly when a dropped field is hardest to see.
        if where.arrive ~= nil then p.arrive = where.arrive end
        if where.mode   ~= nil then p.mode   = where.mode   end
        return p
    end

    where = tostring(where or '')
    if where == '' then return nil, 'no destination named' end

    if where == 'V' or where == 'v' or where == 'player' then
        -- VALIDATED LIKE EVERY OTHER FORM. This branch used to build the goal straight from p.x/p.y,
        -- so a playerPos returning {} produced a goal with nil coordinates -- the one contract every
        -- other branch enforces, skipped on the path most likely to be used.
        local p = addrPoint(D.playerPos and D.playerPos() or nil)
        if not p then return nil, 'V has no usable world position yet' end
        p.key = 'V'
        -- READ OFF THE PLAYER, so the height is a floor somebody is standing on. Without this a goal
        -- of V was ground-cast like an interpolated dot, and the road bake put it at STREET level --
        -- 100m below V standing in the H10 apartment.
        p.zKnown = true
        -- THIRD PERSON, like every other label. These render into a line addressed TO the NPC --
        -- "you are on your way to ..." -- so "you" there would come out "on your way to you".
        p.label = 'V'
        return p
    end

    if where == 'home' or where == 'work' then return fromSituation(npcId, where) end

    local kind = where:match('^poi:(.+)$')
    if kind then return fromPoi(kind, near) end

    local who = where:match('^npc:(.+)$')
    if who then return fromNpc(who) end

    -- A COORDINATE, TYPED. Every other form NAMES a place and looks its point up; this one carries
    -- the point. It exists so an arrival can be watched from the same metre every firing -- `poi:`
    -- and `home` land where the bake says, and V moves the moment you step aside.
    local spot = where:lower():match('^custom_spot:(.*)$')
    if spot then
        local sx, sy, sz = spot:match('^%s*(-?[%d%.]+)%s*,%s*(-?[%d%.]+)%s*,%s*(-?[%d%.]+)%s*$')
        if not sx then
            return nil, ('CUSTOM_SPOT needs "x,y,z" -- got "%s"'):format(spot)
        end
        -- THROUGH addrPoint, so the origin guard and the numeric check are the ones every other form
        -- gets rather than a second opinion typed out here.
        local p = addrPoint({ x = tonumber(sx), y = tonumber(sy), z = tonumber(sz) })
        if not p then
            return nil, ('CUSTOM_SPOT "%s" is not a place'):format(spot)
        end
        p.key   = 'custom_spot'
        p.label = 'a marked spot'
        -- zKnown, FOR THE REASON THE V BRANCH SETS IT. A typed height is one somebody read standing
        -- there; without the flag a goal thirty floors up is ground-cast and lands in the street.
        p.zKnown = true
        return p
    end

    -- NOT A GUESS. An unknown form is a caller mistake and saying so is how it gets fixed; falling
    -- back to V would send somebody the wrong way and look like it worked.
    return nil, ('"%s" is not a destination I know -- try V, home, work, poi:<kind>, npc:<key>, '
                 .. 'or CUSTOM_SPOT:x,y,z'):format(where)
end

Destination.POI_RADIUS_M = POI_RADIUS_M

return Destination
