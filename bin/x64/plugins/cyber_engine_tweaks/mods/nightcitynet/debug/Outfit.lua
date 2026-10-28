--[[
debug/Outfit.lua -- the dress/undress console globals. No UI: these are typed, not clicked.

Global by necessity -- that is what makes them reachable from the CET console. They queue onto the
same Bridge drain the buttons use, so the game calls land on the game thread and never the
console's.
]]

local Outfit = {}

local NCN             = require('NCNNatives')
local Eid             = require('identity/Eid')

-- What the body is wearing NOW, or why that could not be read.
local function wearingOf(t)
    local look, why = NCN.ReadLook(Eid.Of(t))
    return look and look.wearing or ('(not read: ' .. tostring(why) .. ')')
end

-- The base body's cut ('wa', 'pma', ...); '' = do not filter, never "fits nothing".
local function bodyTypeOf(t)
    local look = IsDefined(t) and NCN.ReadLook(Eid.Of(t)) or nil
    return (look and look.bodyType) or ''
end

-- What the template offers; a read that could not ask is `none` with the reason.
local function looksOf(t)
    local l, why = NCN.ReadTemplateLooks(Eid.Of(t))
    return l or { status = 'none', current = '', appearances = {}, template = '', why = tostring(why) }
end
local _pending = require('debug/Bridge').pending

-- Console commands for the outfit pair, so undress/redress is reachable without hunting for a button.
-- Both QUEUE onto the same drain the buttons use, so the game calls run on the game thread and never on
-- the console's. Global by necessity -- that is what makes them typeable in the CET console.
local function queueOutfit(fn)
    _pending[#_pending + 1] = function()
        local t = require('identity/Bodies').LastAimed()
        if IsDefined(t) then fn(t) else print('[NCN] no look-at NPC') end
    end
end
-- `owner = true` -- THE OPERATOR OUTRANKS THE POSE. The wardrobe refuses a change while a pose that
-- undressed the body is running, and this console pair is the manual override for a body that got
-- STUCK undressed -- refusing on the very state that strands it would take away the only recovery.
-- The [ACTION] route keeps the refusal; that is the path that dressed somebody mid-shower.
function NCNUndress() queueOutfit(function(t) NCN.WriteUndress(t, { owner = true }) end) end

-- ROUTE 1 IS GONE FROM HERE. `AddItemToSlot` returns true on a crowd NPC and a VANILLA garment item
-- entity never finishes spawning -- measured over 6 call shapes, 4 appearance spellings and 3 slots,
-- with a prop and a weapon attaching to the same puppet as the control. The sweep that established
-- that (DRESS_TRIES / dressSweep / NCNDress and the TweakDB clothing enumeration behind them) is
-- deleted: it cost a freeze on first press and it only ever swept vanilla clothing.
-- The evidence lives in docs/design/outfit-handoff.md; NCN.AddGarment survives as the correct
-- PLAYER-path implementation.
-- Reopened 2026-09-21 for NON-vanilla items (docs/research/dynamic-npc-appearance.md) -- that is a
-- named TDBID, not a sweep, so nothing here comes back.

function NCNWearVariant(t)
    local l = looksOf(t)
    -- The template HASH says which .ent answered: a "tube dancer" name can belong to the GROUND dancer
    -- entity, whose mod reuses the same `service__tubedancer_wa_` prefix (`..._05_ground` lives in service_dancer_wa.ent).
    print(('[NCN][variant] status=%s current=%q  template hash=%s  why=%s'):format(
          tostring(l.status), tostring(l.current), tostring(l.template), tostring(l.why)))
    print(('[NCN][variant] template appearances: %s'):format(table.concat(l.appearances or {}, ' ')))
    local ours = {}
    for _, nm in ipairs(l.appearances or {}) do
        -- `_ncn` with NO trailing underscore: the generator tags the build into the name
        -- (`_ncn5_dress`), and matching `_ncn_` rejected every tagged variant -- the log then said
        -- "patch did not land" about an archive that was mounted and correct.
        if tostring(nm):find('_ncn', 1, true) then ours[#ours + 1] = tostring(nm) end
    end
    print(('[NCN][variant] template lists %d appearance(s), %d ours: %s')
          :format(#(l.appearances or {}), #ours, table.concat(ours, ' ')))
    if #ours == 0 then
        print('[NCN][variant] patch did not land -- nothing named *_ncn* on this entity')
        return
    end
    -- Match `<their look>_ncn<anything>_dress`, not one exact spelling. The generator tags the build
    -- into the name (`--prefix ncn5`), so the appearance list above SAYS which archive is mounted --
    -- an archive only remounts on a full restart, and a Lua reload looks identical in the log. Two
    -- rounds were spent unable to tell a bad build from a stale one.
    local want
    for _, nm in ipairs(ours) do
        if nm:match('^' .. tostring(l.current):gsub('%p', '%%%0') .. '_ncn.*_dress$') then
            want = nm; break
        end
    end
    if not want then
        print(('[NCN][variant] no variant for THIS dancer (%q); ours cover other looks only'):format(l.current))
        return
    end
    print(('[NCN][variant] applying %s'):format(want))
    NCN.WriteChooseLook(t, want, false)
    require('lib/Cron').After(2.0, function()
        if not IsDefined(t) then return end
        -- DUMP THE LIVE COMPONENTS, not just the wearing line. "no legs" is a claim about geometry
        -- and the wearing line cannot express it; what the body component ended up pointing at,
        -- with which material and mask, can.
        local comps
        pcall(function() comps = t:GetComponents() end)
        for _, c in ipairs(comps or {}) do
            local nm, cls, app, mask, on = '', '', '', '', ''
            pcall(function() nm = NameToString(c.name) end)
            pcall(function() cls = NameToString(c:GetClassName()) end)
            if cls:find('Mesh', 1, true) then
                pcall(function() app = NameToString(c.meshAppearance) end)
                pcall(function() mask = tostring(c.chunkMask) end)
                pcall(function() on = tostring(c:IsEnabled()) end)
                local hash = ''
                pcall(function() hash = tostring(c.mesh.hash) end)
                print(('[NCN][variant]   %-42s mat=%-22s on=%-5s mask=%s mesh=%s')
                      :format(nm, app, on, mask, hash))
            end
        end
        local a = looksOf(t)
        print(('[NCN][variant] +2s current=%q  wearing=%s')
              :format(tostring(a.current), wearingOf(t)))
    end)
end

-- WHICH REGION IS THE CHEST? A body mesh is 44 chunks = 11 regions x 4 LODs, but the region ORDER is
-- per-mesh: the vanilla set for this dress (2,3,4,5,6,7,9) is authored against CDPR's body, and Curvy
-- ships a re-exported one. So hide ONE region per press on the LIVE component and watch. The answer is
-- whichever press makes the breasts disappear -- no restart, no rebuild, no guessing.
local _maskRegion = -1
local _solo = false
-- A body carries more than one tier-0 mesh and the cover is on the SECOND (her chrome shell), so
-- taking the first match aimed every press at the body.
local _maskBodyIdx = 1

local function u64(s)
    local loader = loadstring or load
    if not loader then return nil end
    local ok, f = pcall(loader, 'return ' .. s)
    if not ok or not f then return nil end
    local ok2, v = pcall(f)
    return ok2 and v or nil
end
local FULL_MASK = u64('18446744073709551615ULL')

-- Every tier-0 component, in component order -- the probe's candidate list.
local function tier0Of(t)
    local comps
    pcall(function() comps = t:GetComponents() end)
    local out = {}
    for _, c in ipairs(comps or {}) do
        local nm = ''
        pcall(function() nm = NameToString(c.name) end)
        if nm:lower():match('^t0_') then out[#out + 1] = { cp = c, name = nm } end
    end
    return out
end

-- MINED, not guessed (tools/gen_appearance_variants.py --mine over service__sexworker_wa.app):
--   t1_098_wa_tank__bra_doll_prostitute -> 8,9,10     a BRA covers the bust and little else
--   t2_014_wa_dress__chic               -> 2,3,4,5,6,7,9
-- The dress takes 9 but not 8/10, which is enough for a VANILLA bust and not for a bigger one --
-- the parts living in 8 and 10 are exactly what pokes through. This is the union.

-- DRESS WHOEVER IS IN FRONT OF YOU, no archive and no restart. Repurpose a garment component the NPC
-- already has (NOM's rule: any mesh component that is not the base body/eyes/teeth/hair), point it at
-- a mesh, and mask the skin that mesh covers. The archive route needs the NPC to be an entity we
-- pre-baked; this one does not care what they are.
function NCNDressLive(t, meshPath)
    local path = meshPath or
        -- THE MATCHED CUT, and the default on purpose. The `pwa` (player) cut of this same dress was
        -- here first and it answered the question it was put here for: 2026-07-31, on a wa NPC, it
        -- SKINNED CORRECTLY -- so ChangeResource does rebind a foreign mesh -- and the body poked
        -- through it, because a player-cut garment is not shaped for a citizen body.
        --
        -- That is the case the no-mask claim below already excluded ("a garment paired with the body
        -- it was cut for does not intersect it"), so it never tested the claim. This path does: same
        -- dress, same author, `wa` instead of `pwa`, cut for the body the NPC actually has. Clean
        -- here means matched cuts need no mask at all, and the whole per-garment mask table is
        -- unnecessary for same-body-type dressing. Poke-through here means it IS necessary -- and
        -- the regions for this exact mesh are already mined: 2,3,4,5,6,7,9 (see the table above).
        'base\\characters\\garment\\citizen_formal\\torso\\t2_014_dress__chic\\t2_014_wa_dress__chic.mesh'
    local function isBaseMesh(low)
        return low:match('^[tahlswig]0_') or low == 'body' or low == 'base'
            or low:find('eyes', 1, true) or low:find('teeth', 1, true) or low:match('^hh_')
    end
    local comps
    pcall(function() comps = t:GetComponents() end)

    local pick, pickName, body, bodyName
    for _, c in ipairs(comps or {}) do
        local nm, cls = '', ''
        pcall(function() nm = NameToString(c.name) end)
        pcall(function() cls = NameToString(c:GetClassName()) end)
        local low = nm:lower()
        if low:match('^t0_') and not body then body, bodyName = c, nm end
        if not pick and cls:find('Mesh', 1, true) and not cls:find('SkinnedCloth', 1, true)
           and not cls:find('Physical', 1, true) and not isBaseMesh(low) then
            pick, pickName = c, nm
        end
    end
    if not pick then
        print('[NCN][live] no repurposable garment component -- this NPC is base body only')
        return
    end

    -- NO MASK. Masking here used a region set mixed from two different bodies, and the whole idea
    -- turned out to be unnecessary: the archive route works with the body fully drawn, because a
    -- garment paired with the body it was cut for does not intersect it. Mask only if a real
    -- intersection shows up, and then with regions mined for THAT mesh.
    local okR = pcall(function() pick:ChangeResource(path) end)

    -- The resource swap lands a moment later; re-toggle after it, the way NOM does.
    require('lib/Cron').After(0.2, function()
        pcall(function() pick:Toggle(false); pick:Toggle(true) end)
        if body then pcall(function() body:Toggle(false); body:Toggle(true) end) end
        print(('[NCN][live] wearing=%s'):format(wearingOf(t)))
    end)
    print(('[NCN][live] repurposed %q (body %q masked) -> %s  ChangeResource=%s')
          :format(pickName, bodyName or 'none', path, tostring(okR)))
end

-- OCCASION -> CLOTHES. data/outfit_categories.json holds the curated globs; see its header for why
-- this axis has to be ours (CDPR files garments by identity -- gang, corp, citizen class -- and
-- nothing in the game groups them by what someone is DOING).
--
-- Loaded once, lazily, and a missing file is reported rather than silently yielding no categories:
-- an empty category list and a category that found no garments are different problems.
local _outfitCats = nil
local function outfitCategories()
    if _outfitCats then return _outfitCats end
    local f = io.open('data/outfit_categories.json', 'r')
    if not f then
        print('[NCN][dress] data/outfit_categories.json missing -- no categories')
        _outfitCats = {}
        return _outfitCats
    end
    local raw = f:read('*a')
    f:close()
    local ok, decoded = pcall(function() return require('lib/json').decode(raw) end)
    _outfitCats = (ok and type(decoded) == 'table' and decoded.categories) or {}
    return _outfitCats
end

-- The category names a body can be DRESSED into, sorted, for a UI list or an action-argument enum.
-- Classification-only categories (underwear/sleep/nude carry `words` and no `patterns`) are skipped:
-- offered here they dress nothing and misreport it as "nothing cut for this body".
function NCNOutfitCategories()
    local names = {}
    for k, cat in pairs(outfitCategories()) do
        if type(cat) == 'table' and #(cat.patterns or {}) > 0 then names[#names + 1] = k end
    end
    table.sort(names)
    return names
end

-- DRESS FOR AN OCCASION. Unions the category's patterns, keeps one garment per slot, wears it.
-- Every pattern is searched separately because MeshFind takes one glob; the slot dedupe runs over
-- the union, so a category whose torso comes from one folder and shoes from another still composes.
function NCNDressCategory(t, category)
    if not IsDefined(t) then print('[NCN][dress] no NPC'); return end
    local cat = outfitCategories()[category]
    if not cat then
        print(('[NCN][dress] no such category %q -- have: %s')
              :format(tostring(category), table.concat(NCNOutfitCategories(), ', ')))
        return
    end

    local body = bodyTypeOf(t)
    local seen, wear = {}, {}
    for _, pat in ipairs(cat.patterns or {}) do
        local found = NCNFindGarments(t, pat, 8)
        for _, p in ipairs(found) do
            local leaf = p:match('([^\\/]+)$') or p
            local slot = leaf:match('^(%a%d)_')
            -- A TIER-0 MESH IS A BODY, NOT CLOTHING, and one is filed under citizen_casual --
            -- measured, `t0:1` in the street sweep. Placed as a garment it would put a second body
            -- on her. The `%a0_` shape covers t0/h0/a0; l0 is legitimate legwear and stays.
            local tier0 = slot and slot:match('^[tha]0$')
            if slot and not tier0 and not seen[slot] then
                seen[slot] = true
                wear[#wear + 1] = p
            end
        end
    end

    if #wear == 0 then
        print(('[NCN][dress] %s: nothing in this category is cut for a %q body')
              :format(category, body ~= '' and body or '?'))
        return
    end
    print(('[NCN][dress] %s (%s): %d piece(s)')
          :format(category, tostring(cat.label or ''), #wear))
    NCNDressOutfit(t, wear)
end

-- SUNGLASSES ON OUTSIDE, OFF INDOORS -- and the same for jewellery or a hat. A component she already
-- carries switched on or off: no path, no mask, no depot read, and it undoes itself, which makes it
-- the one outfit operation cheap enough to run off a trigger rather than a button.
--
-- Reports what it found rather than what it did, because "she is not wearing sunglasses" and "she
-- owns no sunglasses" are different answers and only one of them is worth acting on again.
function NCNAccessory(t, kind, on)
    if not IsDefined(t) then print('[NCN][acc] no NPC'); return 0 end
    local n, moved = NCN.WriteAccessory(t, kind, on, 'operator')
    if not n then print('[NCN][acc] ' .. tostring(moved)); return 0 end
    if n == 0 then
        local have = {}
        for _, a in ipairs(NCN.ReadAccessories(t) or {}) do
            have[#have + 1] = ('%s(%s%s)'):format(a.word, a.kind, a.enabled and '' or ', off')
        end
        print(('[NCN][acc] she owns no %s. Has: %s')
              :format(kind, #have > 0 and table.concat(have, ', ') or 'no accessories at all'))
        return 0
    end
    -- WHAT MOVED, not what she owns. Those were the same number until a pick could fail to reach a
    -- kind she demonstrably has, and then this line cheerfully reported a change that never happened.
    if (moved or 0) == 0 then
        print(('[NCN][acc] she owns %d %s but NOTHING MOVED -- the pick did not reach them')
              :format(n, kind))
    else
        print(('[NCN][acc] %s %s -> %d of %d component(s)'):format(kind, on and 'ON' or 'OFF', moved, n))
    end
    return n
end

-- FIND GARMENTS THIS NPC CAN ACTUALLY WEAR. NCN.MeshFind globs the path dictionary (544,498 entries
-- with redfs.path_list set); this drops everything not cut for her body, which is the whole
-- reliability story -- see body/NameGrammar BodyTypeOfName for the measurement behind that.
-- Returns { paths }, bodyType, total-before-filtering.
function NCNFindGarments(t, pattern, limit)
    local body = bodyTypeOf(t)
    -- Ask for more than we need: the filter throws away every other cut of the same garment, so a
    -- limit applied before it would hand back mostly ineligible rows.
    local found, total, err = NCN.MeshFind(pattern, tostring((limit or 8) * 40))
    if err then print('[NCN][dress] find FAILED: ' .. tostring(err)); return {}, body, 0 end

    -- ONE PER SLOT, AND IT HAS TO HAPPEN HERE. Taking the first N that fit her cut returns whatever
    -- the slot mix happens to be -- citizen_formal is 15 t1 against 4 l1 and 6 s1, so "the first 8"
    -- was eight shirts, which dressing then deduped to one. She got a top and no shoes. Picking one
    -- per slot at SEARCH time is what makes the candidate list an outfit instead of a bin.
    --
    -- A set-wide pattern is therefore the useful kind: base\characters\garment\<set>\*.mesh spans
    -- torso, legs and feet in one authored wardrobe, so the pieces belong together.
    local seen, keep = {}, {}
    for _, p in ipairs(found) do
        if NCN.FitsBody(p, body) then
            local leaf = p:match('([^\\/]+)$') or p
            local slot = leaf:match('^(%a%d)_') or ('?' .. #keep)
            if not seen[slot] then
                seen[slot] = true
                keep[#keep + 1] = p
                if #keep >= (limit or 8) then break end
            end
        end
    end
    return keep, body, total
end

-- DRESS AN NPC IN SEVERAL GARMENTS AT ONCE -- what NCNDressLive is not. That one re-meshes exactly
-- ONE component, which is why pressing it put a dress ON TOP of the clothes the NPC already had: it
-- adds a garment, it does not change an outfit.
--
-- An outfit is two operations. HIDE what is on her (her baked look is a set of live components, and
-- nothing removes them but us), then place the new pieces. Both halves already worked separately.
--
-- THE CEILING IS COMPONENTS, NOT GARMENTS. We repurpose meshes she already carries and cannot add
-- any, so a crowd NPC baked in a single outfit may have room for two pieces and no more. Said out
-- loud in the report rather than silently dropping the tail, because "it ignored my shoes" and "she
-- has nowhere to put shoes" are different problems.
function NCNDressOutfit(t, paths)
    if not IsDefined(t) then print('[NCN][dress] no NPC'); return end
    paths = paths or {}
    if #paths == 0 then print('[NCN][dress] no garment paths given'); return end

    local body = bodyTypeOf(t)

    -- Validate BEFORE touching anything. A path this install lacks renders nothing and reports
    -- nothing (Natives_Mesh.cpp), and half-dressing an NPC and then failing is worse than refusing.
    local wear = {}
    for _, p in ipairs(paths) do
        local exists = ''
        pcall(function() exists = tostring(NCN.ResourceExists(p)) end)
        if exists:match('^no') then
            print(('[NCN][dress] SKIP %s -- not in this depot'):format(p))
        elseif not NCN.FitsBody(p, body) then
            -- Not fatal, but it is the known cause of poke-through, so it is refused rather than
            -- applied and blamed on masking later.
            local facts = NCN.NameFacts(((p:match('([^\\/]+)$') or ''):gsub('%.mesh$', '')), '')
            print(('[NCN][dress] SKIP %s -- cut is %q, this body is %q')
                  :format(p, tostring(facts and facts.bodyType or '?'), body))
        else
            wear[#wear + 1] = p
        end
    end
    if #wear == 0 then print('[NCN][dress] nothing wearable after validation'); return end

    -- ONE GARMENT PER SLOT+LAYER, or it is a pile rather than an outfit. First run of this placed
    -- all EIGHT dresses a `*dress*` search returned, onto eight separate components, at once.
    --
    -- Keyed on CDPR's own `<slot><layer>` prefix (`t1` inner torso, `t2` outer, `l1` legs, `s1`
    -- feet): t1 with t2 is real layering and must survive, two t2 is the stack. Names carrying no
    -- slot code are kept as-is -- an unrecognised name is not evidence of a conflict.
    local byslot, outfit, stacked = {}, {}, 0
    for _, p in ipairs(wear) do
        local leaf = p:match('([^\\/]+)$') or p
        local slot = leaf:match('^(%a%d)_')
        if slot and byslot[slot] then
            stacked = stacked + 1
        else
            if slot then byslot[slot] = true end
            outfit[#outfit + 1] = p
        end
    end
    if stacked > 0 then
        print(('[NCN][dress] %d garment(s) dropped -- already had one for that slot (an outfit, not a pile)')
              :format(stacked))
    end
    wear = outfit

    local function isBaseMesh(low)
        return low:match('^[tahlswig]0_') or low == 'body' or low == 'base'
            or low:find('eyes', 1, true) or low:find('teeth', 1, true) or low:match('^hh_')
    end

    local comps
    pcall(function() comps = t:GetComponents() end)
    local slots = {}
    for _, c in ipairs(comps or {}) do
        local nm, cls = '', ''
        pcall(function() nm = NameToString(c.name) end)
        pcall(function() cls = NameToString(c:GetClassName()) end)
        local low = nm:lower()
        if cls:find('Mesh', 1, true) and not cls:find('SkinnedCloth', 1, true)
           and not cls:find('Physical', 1, true) and not isBaseMesh(low) then
            -- The leading letter is the body region the component claims (t torso, l legs, s feet,
            -- g hands, h head, i accessory). Both halves below turn on it.
            slots[#slots + 1] = { comp = c, name = nm, region = low:match('^(%a)%d_') }
        end
    end
    if #slots == 0 then
        print('[NCN][dress] no repurposable garment components -- this NPC is base body only')
        return
    end

    -- WHICH REGIONS THIS OUTFIT TOUCHES. Only these get stripped and only these get written to --
    -- the first cut hid ALL 20 of a dressed NPC's components and re-enabled only the 2 it re-meshed,
    -- which took her sunglasses, jewellery and shoes off to put a dress on, and wrote the dress over
    -- whichever component happened to come first in the list.
    local dressing = {}
    for _, p in ipairs(wear) do
        local leaf = p:match('([^\\/]+)$') or p
        local r = leaf:match('^(%a)%d_')
        if r then dressing[r] = true end
    end

    -- Strip only what the new clothes replace. A dress supersedes her torso layers; it says nothing
    -- about her glasses, so they stay on. Changing clothes is not undressing.
    --
    -- AND ACCESSORIES SURVIVE EVEN THEIR OWN REGION. Region scoping alone already spared them, but
    -- only as a side effect of nobody having searched for `h1_`/`i1_` yet -- one pattern that did
    -- would have taken her sunglasses off to put a hat on, because they share the `h` letter. An
    -- accessory is not a layer of an outfit: it is a thing she puts on and takes off for its own
    -- reasons (indoors, outdoors), so it is only ever touched by a request that names its KIND --
    -- NCN.WriteAccessory -- never as collateral of dressing.
    local hidden, spared = 0, 0
    for _, s in ipairs(slots) do
        if s.region and dressing[s.region] then
            local facts = NCN.NameFacts(s.name, '')
            local kind = (facts and facts.kind) or ''
            -- Face marks share the `h` region letter with hats, so a headwear search would otherwise
            -- take her makeup off to put a cap on. Her face is not a layer of an outfit.
            if kind == 'eyewear' or kind == 'jewelry' or kind == 'makeup' or kind == 'tattoo'
               or kind == 'freckles' or kind == 'scar' then
                spared = spared + 1
            else
                pcall(function() s.comp:Toggle(false) end)
                hidden = hidden + 1
            end
        end
    end

    -- Place each garment on a component of ITS OWN region, so a torso mesh lands on a torso
    -- component. Falling back to any free component is deliberate -- a garment with nowhere natural
    -- to go still renders, and NOM does the same after its word-scoring fails -- but a region match
    -- is tried first, always.
    local used, placedSlots = {}, {}
    for _, p in ipairs(wear) do
        local leaf = p:match('([^\\/]+)$') or p
        local want = leaf:match('^(%a)%d_')
        local pick
        for i, s in ipairs(slots) do
            if not used[i] and want and s.region == want then pick = i; break end
        end
        if not pick then
            for i, s in ipairs(slots) do if not used[i] then pick = i; break end end
        end
        if not pick then break end
        used[pick] = true
        local s = slots[pick]
        if pcall(function() s.comp:ChangeResource(p) end) then placedSlots[#placedSlots + 1] = s end
    end
    local placed = #placedSlots

    require('lib/Cron').After(0.2, function()
        for _, s in ipairs(placedSlots) do
            pcall(function() s.comp:Toggle(false); s.comp:Toggle(true) end)
        end
        print(('[NCN][dress] wearing=%s'):format(wearingOf(t)))
    end)
    print(('[NCN][dress] region(s) %s: hid %d of her own, kept the rest%s')
          :format((function()
              local ks = {}
              for k in pairs(dressing) do ks[#ks + 1] = k end
              table.sort(ks)
              return #ks > 0 and table.concat(ks, ',') or '?'
          end)(), hidden,
          spared > 0 and ('  (%d accessory(s) left on -- use Sunglasses on/off for those)')
                         :format(spared) or ''))

    local dropped = #wear - placed
    print(('[NCN][dress] body=%s  placed %d/%d garment(s) into %d component(s)%s')
          :format(body ~= '' and body or '?', placed, #wear, #slots,
                  dropped > 0 and (('  -- %d dropped, she has nowhere to put them'):format(dropped))
                  or ''))
end

-- SWAP THE BODY ITSELF, not a garment. Same mechanism as NCNDressLive one function up -- a
-- ChangeResource on a live component, then the re-toggle that makes the engine pick it up -- pointed
-- at the component that one deliberately excludes. `isBaseMesh` there exists to keep `t0_` OUT of the
-- garment pick; here `t0_` IS the target, so the two never fight over a component.
--
-- WHY A PATH AND NOT A PICKER. ChangeResource takes a literal depot path, and at runtime a mesh is a
-- hash with the string long gone -- so the path has to be BROUGHT. Two ways to get one:
--   * aim at an NPC wearing the body you want and press "RedFS: this body" (NCN_MeshPathFromHash).
--     It resolves against the dictionary RedFS builds from the CR2W IMPORT TABLES of files it has
--     read -- an .app names its meshes by PATH, not by hash, which is why this works at all and why
--     a mod-invented path IS reachable once something referencing it has been read. A body scan
--     teaches the whole depot; measured offline 2026-08-19: 619,976 paths, 47 of 60 vanilla bodies
--     named with no WolvenKit list loaded. "(exists, name unknown)" therefore usually means the
--     dictionary is still cold, not that the path is unknowable -- the reply prints its size.
--   * paste one from a scan.
--
-- NOT PERSISTENT, and the print says so rather than letting it look broken later: this is a live
-- component edit, so streaming the NPC out or loading a save puts the original body back.
--
-- opts.app sets the material set the INCOMING mesh ships with (a swap that keeps the old one asks the
-- new mesh for a name it may not have, and those chunks then render as nothing); opts.mask clears the
-- outgoing body's chunk mask, which was computed for a body this one is not. Returns what was there,
-- so a caller can put it back before the re-stream does.
function NCNSwapBody(t, meshPath, opts)
    opts = opts or {}
    local path = meshPath or ''
    if path == '' then
        -- A body that is VISIBLY not the common one, so "nothing changed" cannot be confused with
        -- "it worked". The first default here was `t0_002_wa_prostitute__full`, and the first NPC it
        -- was tried on already wore exactly that (component `t0_014_wa__c_base_prostitute`) -- so a
        -- successful swap and a dead button looked identical. Verified present: 0x6FFB1BA264AC6738.
        path = 'base\\characters\\common\\base_bodies\\woman_average\\t0_000_wa_base__full_breast_big.mesh'
    end

    -- VALIDATE FIRST. `ChangeResource` is a void call behind a pcall, so it returns true for a path
    -- this install does not have -- measured: the literal string "t0_BODY" came back true and of
    -- course rendered nothing. That is the silent failure Natives_Mesh.cpp's NCN_ResourceExists was
    -- written for ("pointing a component at a path this install lacks renders nothing and reports
    -- nothing"). Ask the depot before touching the component, so a typo says so instead of looking
    -- like a broken feature. RedFS off / native absent -> we cannot check, so proceed and say that
    -- rather than blocking a route that works without it.
    local exists = ''
    pcall(function() exists = tostring(NCN.ResourceExists(path)) end)
    if exists:match('^no') then
        print(('[NCN][swap] REFUSED: %s is not in this depot -- nothing would render. Check the path.')
              :format(path))
        return
    end
    local verdict = (exists:match('^yes') and exists) or ('unverified (' .. exists .. ')')

    local comps
    pcall(function() comps = t:GetComponents() end)

    local body, bodyName
    for _, c in ipairs(comps or {}) do
        local nm = ''
        pcall(function() nm = NameToString(c.name) end)
        if nm:lower():match('^t0_') then body, bodyName = c, nm; break end
    end
    if not body then
        print('[NCN][swap] no t0_ body component on this NPC -- nothing to re-mesh')
        return
    end

    -- READ THE OUTGOING BODY FIRST. A live swap has no undo of its own, and the mesh is a hash the
    -- moment we overwrite it -- so the path has to be resolved while it is still there.
    local prev = { name = bodyName, path = '', app = '', mask = nil }
    pcall(function() prev.app = NameToString(body.meshAppearance) end)
    pcall(function() prev.mask = body.chunkMask end)
    local prevHash = ''
    pcall(function() prevHash = (tostring(body.mesh.hash):gsub('ULL$', '')) end)
    if prevHash ~= '' and prevHash ~= '0' then
        pcall(function() prev.path = (NCN.MeshPathOf(prevHash)) end)
    end

    local okR = pcall(function() body:ChangeResource(path) end)
    -- The material set belongs to the MESH, so it travels with it or the new chunks draw nothing.
    if type(opts.app) == 'string' and opts.app ~= '' then
        pcall(function() body.meshAppearance = CName.new(opts.app) end)
    end

    -- The resource lands a moment later, so the toggle that makes it visible has to wait for it --
    -- exactly the 0.2s NOM uses and NCNDressLive copies.
    require('lib/Cron').After(0.2, function()
        -- CHUNKMASK IS THE THING TO WATCH. The old body had chunks switched off wherever a garment
        -- covered it (poke-through prevention), and that mask is a property of the COMPONENT, not of
        -- the mesh -- so it survives the swap and now masks regions of a body it was never computed
        -- for. Holes are that, not a failed read: the region numbering is per-mesh (see NCNMaskProbe),
        -- so `true` only clears it outright and an exact mask has to be brought by the caller.
        local want
        if opts.mask == true then want = FULL_MASK
        elseif opts.mask ~= nil and opts.mask ~= false then want = opts.mask end
        -- MASK FIRST, THEN THE TOGGLE -- one written after Toggle(true) is never read.
        if want then pcall(function() body.chunkMask = want end) end
        pcall(function() body:Toggle(false); body:Toggle(true) end)
        local mask = ''
        pcall(function() mask = tostring(body.chunkMask) end)
        print(('[NCN][swap] applied; chunkMask=%s%s')
              :format(mask ~= '' and mask or '?',
                      want and ' (set by the caller)' or ' (holes? it is the previous body\'s)'))
    end)
    -- `okR` says the CALL did not throw, and nothing more -- it is true for a path that does not
    -- exist. The depot verdict above is the line worth reading; okR is kept only to catch the case
    -- where the component itself refused.
    print(('[NCN][swap] body %q %s -> %s  depot=%s  called=%s  (live only -- streaming or a save reverts it)')
          :format(bodyName, prev.path ~= '' and prev.path or '(path unknown)', path, verdict, tostring(okR)))
    return prev
end

-- The same swap, under a name a module can call. The global stays for the console.
Outfit.SwapBody = NCNSwapBody

--- Point the region probe at the NEXT tier-0 component, and list the candidates.
--- Restores the one we leave -- otherwise a hole stays on a component nobody is looking at.
function NCNMaskTarget(t)
    local list = tier0Of(t)
    if #list == 0 then print('[NCN][mask] no t0_ component on this NPC'); return end
    local prev = list[_maskBodyIdx]
    if prev and FULL_MASK then
        pcall(function() prev.cp.chunkMask = FULL_MASK end)
        pcall(function() prev.cp:Toggle(false) end)
        pcall(function() prev.cp:Toggle(true) end)
    end
    _maskBodyIdx = (_maskBodyIdx % #list) + 1
    _maskRegion = -1   -- numbering is PER MESH, so a region number does not carry across a switch
    for i, row in ipairs(list) do
        local mh = ''
        pcall(function() mh = tostring(row.cp.mesh.hash) end)
        print(('[NCN][mask] %s [%d/%d] %s  meshHash=%s')
              :format(i == _maskBodyIdx and '->' or '  ', i, #list, row.name,
                      mh ~= '' and mh or 'UNREADABLE'))
    end
end

function NCNMaskProbe(t, step, solo, regions)
    _solo = solo and true or false
    local list = tier0Of(t)
    if #list == 0 then print('[NCN][mask] no t0_ body component on this NPC'); return end
    if _maskBodyIdx > #list then _maskBodyIdx = 1 end
    local body, bodyName = list[_maskBodyIdx].cp, list[_maskBodyIdx].name

    -- CHUNK COUNT FROM THE MESH, never assumed. `i % 11` was hardcoded and is wrong for anything but
    -- an 11-region body: 8ug8ear's is 52 chunks / 13 regions, so "region 2" built a mask spanning
    -- three different regions and read as a result it was not.
    local nChunks = 44
    local mh = ''
    pcall(function() mh = tostring(body.mesh.hash):gsub('ULL$', '') end)
    if mh ~= '' then
        local info = ''
        pcall(function() info = tostring(require('NCNNatives').MeshInfo(mh)) end)
        local n = tonumber(info:match('chunks=(%d+)') or '')
        if n and n > 0 then nChunks = n end
    end

    -- AN EXPLICIT SET IS A WHOLE ANSWER, not the next guess, so it does not touch the stepper --
    -- pressing it twice must give the same body, and an empty set restores the component.
    local want
    if type(regions) == 'table' then
        want = {}
        for _, r in ipairs(regions) do
            local v = tonumber(r)
            if v and v >= 0 and v < nChunks then want[v] = true end
        end
    else
        _maskRegion = _maskRegion + (step or 1)
        if _maskRegion >= nChunks then _maskRegion = -1 end
    end

    -- BUILD THE MASK IN u64, NOT IN LUA NUMBERS. 18446744073709551615 is not representable as a
    -- double (it rounds to 2^64), so subtracting in Lua corrupted the low bits: region 9 printed
    -- ...508288 where the true mask is ...507775, off by 513. Each 2^i term IS exact, so the whole
    -- expression is handed to LuaJIT as ULL literals and subtracted there.
    -- SOLO shows ONLY this chunk. "What just appeared" is far easier to read off a body than "what
    -- just vanished", which is why hide-one-at-a-time kept being ambiguous.
    -- LITERAL CHUNK INDICES throughout -- the numbering NCN_MeshInfo prints and COVER_CHUNKS stores.
    -- A chunk is one LOD of one region, so a full answer names every LOD (else it comes back at range).
    local expr
    if want then
        expr = '18446744073709551615ULL'
        for i = 0, 63 do
            if want[i] then
                expr = expr .. ' - ' .. string.format('%.0f', 2 ^ i) .. 'ULL'
            end
        end
    elseif _solo and _maskRegion >= 0 then
        expr = '0ULL + ' .. string.format('%.0f', 2 ^ _maskRegion) .. 'ULL'
    else
        expr = '18446744073709551615ULL'
        if _maskRegion >= 0 then
            expr = expr .. ' - ' .. string.format('%.0f', 2 ^ _maskRegion) .. 'ULL'
        end
    end
    local m = u64(expr)
    local maskStr = tostring(m):gsub('ULL$', '')
    if not m then print('[NCN][mask] cannot build a u64 literal'); return end

    pcall(function() body.chunkMask = m end)
    -- The write does nothing until the component is re-toggled (same rule as Strip).
    pcall(function() body:Toggle(false) end)
    pcall(function() body:Toggle(true) end)
    -- CAN WE NAME THE BODY AT RUNTIME? The mesh path is a hash, but Codeware ships KnownHashes.txt
    -- (1,102 body paths), so a hash is enough to identify WHICH body -- and a body a mod ADDS
    -- (`dancerbody1.mesh` is not a vanilla path) identifies the SHAPE, not just the slot.
    local meshHash = ''
    pcall(function() meshHash = tostring(body.mesh.hash) end)
    if meshHash == '' then pcall(function() meshHash = tostring(body.mesh) end) end

    local what
    if want then
        what = next(want) and ('chunks ' .. table.concat(regions, ',') .. ' hidden')
               or 'nothing hidden (restored to full)'
    else
        what = ('chunk %s of %d %s'):format(_maskRegion < 0 and 'NONE (reset)' or tostring(_maskRegion),
                                            nChunks, _solo and 'SHOWN ALONE' or 'hidden')
    end
    print(('[NCN][mask] %s [%d/%d] -> %s (mask %s)  meshHash=%s')
          :format(bodyName, _maskBodyIdx, #list, what, maskStr,
                  meshHash ~= '' and meshHash or 'UNREADABLE'))
end

-- `owner = true` for the same reason as NCNUndress: the console is the override, not a caller to police.
function NCNRedress() queueOutfit(function(t) NCN.WriteRedress(t, { owner = true }) end) end

function Outfit.Init() end   -- nothing injected any more; kept for the menu's Init sweep

return Outfit
