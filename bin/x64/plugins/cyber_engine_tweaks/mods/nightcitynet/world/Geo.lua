--[[
world/Geo.lua — the arithmetic about points in the world, in one place. Pure: no globals, no engine,
so a deps-injected module can require it directly.

What seven files copied was never the sqrt, it was each copy's tolerance for a bad input — and that
is the part that drifts. Pinned by cet/tests/test_geo.lua; read it before changing a default.
]]

local Geo = {}

-- 5.4 dropped two-argument atan2; the game is LuaJIT, where it is the only spelling.
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

--- Distance between two points ignoring height, or nil when either point is missing.
---
--- nil, not zero: an unreadable position must not read as "standing on V". An absent x or y *inside*
--- a point is zero, though — the router omits a coordinate on a flat road.
---@param a table|nil {x,y}
---@param b table|nil {x,y}
---@return number|nil metres
function Geo.FlatDist(a, b)
    if not (a and b) then return nil end
    local dx, dy = (a.x or 0) - (b.x or 0), (a.y or 0) - (b.y or 0)
    return math.sqrt(dx * dx + dy * dy)
end

-- nil for junk INSIDE a point too: a `type(p) == 'table'` guard alone lets one through and throws.
local function coord(p)
    if type(p) ~= 'table' then return nil end
    local x, y, z = p[1] or 0, p[2] or 0, p[3] or 0
    if type(x) ~= 'number' or type(y) ~= 'number' or type(z) ~= 'number' then return nil end
    return x, y, z
end

--- How long a polyline is, in metres, in 3-D. Points are ARRAYS — not the keyed {x=,y=} shape
--- FlatDist takes, and feeding one to the other is silently wrong rather than an error.
---
--- A malformed point drops the segments touching it instead of throwing: one junk point out of the
--- native router must not take down an ETA. It does not interpolate across the hole.
---@param path table|nil array of {x,y,z}
---@return number metres  (0.0 for anything unusable)
function Geo.PathMetres(path)
    local len = 0.0
    if type(path) ~= 'table' then return len end
    for i = 2, #path do
        local ax, ay, az = coord(path[i - 1])
        local bx, by, bz = coord(path[i])
        if ax and bx then
            local dx, dy, dz = bx - ax, by - ay, bz - az
            len = len + math.sqrt(dx * dx + dy * dy + dz * dz)
        end
    end
    return len
end

--- The yaw in degrees pointing along (dx, dy). Feed to EulerAngles.new(0,0,yaw):ToQuat().
---
--- Forward at yaw t is (-sin t, cos t), so atan2(-dx, dy) and NOT atan2(dx, dy) — read off vanilla,
--- and HoloStudio had the sign wrong.
---@param dx number
---@param dy number
---@return number degrees
function Geo.Yaw(dx, dy)
    return math.deg(atan2(-dx, dy))
end

--- A lens at `eye`, looking at `to`, pushed `inset` metres along the look so it clears the head it
--- stands in. nil when either point is missing or they coincide. Positive pitch = looking up, the
--- sign the orbit camera (anim/OrbitCam) moves with. docs/design/npc-sight.md §4
---@param eye table|nil {x,y,z}
---@param to table|nil {x,y,z}
---@param inset number|nil metres, default 0.15
---@return table|nil {x,y,z,yaw,pitch,dist}  dist = lens to target
function Geo.LensAt(eye, to, inset)
    if type(eye) ~= 'table' or type(to) ~= 'table' then return nil end
    local ex, ey, ez = eye.x, eye.y, eye.z or 0
    local tx, ty, tz = to.x, to.y, to.z or 0
    if type(ex) ~= 'number' or type(ey) ~= 'number' or type(tx) ~= 'number' or type(ty) ~= 'number' then
        return nil
    end
    local dx, dy, dz = tx - ex, ty - ey, tz - ez
    local flat = math.sqrt(dx * dx + dy * dy)
    local d = math.sqrt(flat * flat + dz * dz)
    if d < 1e-3 then return nil end
    local k = math.min(inset or 0.15, d * 0.5) / d
    return {
        x = ex + dx * k, y = ey + dy * k, z = ez + dz * k,
        yaw = Geo.Yaw(dx, dy),
        pitch = (flat > 1e-4) and math.deg(atan2(dz, flat)) or (dz >= 0 and 90.0 or -90.0),
        dist = d * (1 - k),
    }
end

--- The field of view that fits `height` metres at `dist`, clamped to [lo, hi] degrees.
---@return number degrees
function Geo.FitFov(dist, height, lo, hi)
    local f = (type(dist) == 'number' and dist > 0) and math.deg(2 * math.atan((height or 2.1) / 2 / dist))
              or (hi or 75)
    return math.max(lo or 30, math.min(hi or 75, f))
end

return Geo
