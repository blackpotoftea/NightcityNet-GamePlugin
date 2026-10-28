--[[
Deps.lua — verify injected dependencies at Init, once, loudly.

Every module here takes its siblings by injection (`M.Init({ Party = Party, ... })`), which keeps
them testable and is why the headless tests exist at all. The cost is that a dep is a raw table of
unknown shape: `_Party.Has` is an index on a value nothing knows anything about, so luacheck and
selene cannot flag it -- they check undefined VARIABLES, not fields.

And the usual defensive idiom makes it silent:

    if _Party and _Party.Has and _Party.BodyOf then ... end

`Party` exports `Is`, not `Has`. That guard was false forever, the branch never ran, and nobody was
ever chosen to react -- through two live sessions, with the test passing because its stub had
invented `Has`. Without the guard it would have thrown on the first call and been found in minutes.

So: DECLARE what a module needs and check it at Init. A missing name is an authoring error, it is
found at boot rather than at the first event, and the call sites drop their guards -- which is the
half that actually buys the loudness back.
]]

local Deps = {}

--- @param who   string  the module doing the asking, for the message
--- @param deps  table   what Init was handed
--- @param spec  table   dep name -> array of function names it must expose
--- @param consequence string|nil  what a miss actually costs, when it is not the default. Most
---              callers go quiet, so the default says so -- but turn/Events keeps emitting past a
---              bad dep on purpose (a lost event costs a MEMORY, worse than reading soft), and an
---              operator told "DISABLED" goes looking for events that stopped and finds them
---              arriving. The alarm's whole job is diagnosis; it must not misdescribe the symptom.
--- @return boolean      true when every name is present
---
--- Optional deps are simply left out of `spec`: absent is fine, present-but-wrong is not.
function Deps.Check(who, deps, spec, consequence)
    local missing = {}
    for name, fns in pairs(spec or {}) do
        -- THE SPEC ITSELF IS CHECKED FIRST. `{ Party = { Is = true } }` and `{ Party = 'Is' }` both
        -- have no array part, so `ipairs` finds nothing, the loop below never runs and the entry
        -- passes verifying nothing -- the original silent-pass, one level up, inside the checker
        -- written to stop it.
        if type(fns) ~= 'table' or #fns == 0 then
            missing[#missing + 1] = name .. ' (bad spec: expected a list of function names)'
            fns = {}
        end
        local dep = (type(deps) == 'table') and deps[name] or nil
        if dep == nil then
            missing[#missing + 1] = name .. ' (not injected)'
        elseif type(dep) ~= 'table' then
            missing[#missing + 1] = name .. ' (' .. type(dep) .. ', expected a table)'
        else
            for _, fn in ipairs(fns) do
                if type(dep[fn]) ~= 'function' then
                    missing[#missing + 1] = name .. '.' .. fn
                end
            end
        end
    end

    if #missing == 0 then return true end
    -- `or`, not `and or`: consequence is a string or nil, never false, so this cannot flip.
    local cost = (type(consequence) == 'string' and consequence ~= '') and consequence
                 or 'that feature is DISABLED rather than silently doing nothing'
    print('[NCN][deps] ' .. who .. ' was injected a dependency that does not have what it asks for: '
          .. table.concat(missing, ', ') .. ' -- ' .. cost .. '.')
    return false
end

return Deps
