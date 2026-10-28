--[[
debug/Pose.lua -- build the QsTransform Boneware's additive channel takes (v0.1.3+). The Facial panel's.

ONE PLACE, because getting it wrong is invisible. A QsTransform carries translation, rotation AND
scale, and Boneware MULTIPLIES all three into the sampled pose (Translation +=, Rotation *=,
Scale *=), so a field left at whatever the constructor zero-filled is not "no change": a zero Scale
collapses the bone and a zero Rotation quat flattens it. Every field is written here, every time,
rather than trusting QsTransform.new()'s defaults.

Pre-v0.1.3 Boneware owned this in three typed methods (AddPoseAdditiveScale / Rotation /
Translation, each building `new QsTransform()` and setting one field); v0.1.3 collapsed them into
one QsTransform argument and handed the identity question to the caller. This is our half of that.
docs/design/boneware-1-3-migration.md §1.

No state and no game objects -- only the struct constructors its callers already use -- so a
deps-injected module may require it directly, like world/Geo.
]]

local Pose = {}

--- Additive{ rot =, trans =, scale = } -> QsTransform, or nil + why.
--- Every field is optional and gets its identity. `scale` also takes a number (the uniform case).
--- The constructors are CET globals that do not exist at require time, so they are reached here.
function Pose.Additive(opts)
    opts = opts or {}
    local scale = opts.scale
    local ok, t = pcall(function()
        local q = QsTransform.new()
        q.Translation = opts.trans or Vector4.new(0.0, 0.0, 0.0, 0.0)
        -- EulerAngles:ToQuat rather than Quaternion.new(i,j,k,r) -- one fewer field-order
        -- assumption, and it is how the facial tick builds its jaw rotation.
        q.Rotation = opts.rot or EulerAngles.new(0.0, 0.0, 0.0):ToQuat()
        if type(scale) == 'number' then
            -- w is 1 because Scale.w multiplies too and 1 leaves the sampled pose's own w alone.
            -- The old path built its w with the native Vector4.Vector3To4, whose W is not readable
            -- from the game scripts -- so this may change that component. Nothing we drive reads it.
            q.Scale = Vector4.new(scale, scale, scale, 1.0)
        else
            q.Scale = scale or Vector4.new(1.0, 1.0, 1.0, 1.0)
        end
        return q
    end)
    -- DEFENSIVE, not a live path: QsTransform, Vector4 and EulerAngles are base-game RTTI types, so
    -- a missing Boneware does not surface here -- it surfaces as the entity lacking the methods.
    -- Still named rather than swallowed, because a caller that silently wrote nothing is the one
    -- failure nobody would find.
    if not ok or t == nil then return nil, 'QsTransform: ' .. tostring(t) end
    return t
end

return Pose
