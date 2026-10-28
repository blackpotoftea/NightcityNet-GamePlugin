--[[
Cron.lua
Timed Tasks Manager

Copyright (c) 2021 psiberx

-- NCN FORK ---------------------------------------------------------------------------------------
Vendored v1.0.2, forked for two defects in Cron.Update plus one instrument -- this block, addTimer,
and the loop below, nothing else.
cet/tests/test_cron.lua pins all three: a vendor bump reverts a fork silently and only a test notices.

1. A TIMER WAS SKIPPED ON EVERY REMOVAL. `table.remove(timers, i); i = i - 1` inside an ipairs loop --
   assigning the control variable is a NO-OP in Lua, so the entry that shifted into slot `i` went
   unvisited that pass and fired a frame late. Fixed by iterating BACKWARDS. Not an edge case: ~77
   Cron.Halt call sites in cet/, commonly a timer halting itself from its own callback.

2. A THROWING CALLBACK STOPPED EVERY TIMER AFTER IT. `timer.callback(timer.args)` was unguarded and the
   list order is stable, so one bad job took out the rest every frame, forever. Fixed with a pcall.

3. WHICH JOB RAN LONG WAS UNANSWERABLE. The step timer measures Cron as ONE number -- 0.154 ms/frame
   self with a max of 180 ms on 2026-08-21, and 141 ms in an earlier dump, so it recurs -- and 63
   registrations across cet/ share that row. A timer has no name of its own, only a counter id, so
   the REGISTRANT supplies one: `Cron.Every(0.25, fn, { name = 'freeze:poll' })`. Everything else
   lands in a single `cron:unnamed` row.

   NAMING IS OPT-IN ON PURPOSE. Finding one outlier does not need 63 labels -- it needs to know
   whether the outlier is inside `cron:unnamed`, and then a name on each suspect until it is not.

   DERIVED FROM `debug.getinfo` FIRST, AND THAT WAS WRONG TWICE OVER. CET's sandbox has no `debug`
   library, so the index took the mod down at the first Cron.Every in the load order
   (FreezeWatch.Init). Guarding it would have fixed the crash and left the instrument useless: with
   `debug` absent every label falls back to the counter id, so the call site resolves only in the
   headless tests -- which is the one place nobody needs it. An instrument that can only be verified
   where it cannot be used is not an instrument. Hazard 6, one level up.
-- END NCN FORK -----------------------------------------------------------------------------------
]]

local Perf = require('debug/Perf')   -- a module path, not the Lua library. See fork note 3.

local Cron = { version = '1.0.2' }

local timers = {}
local counter = 0

---@param timeout number
---@param recurring boolean
---@param callback function
---@param args
---@return any
local function addTimer(timeout, recurring, callback, args)
	if type(timeout) ~= 'number' then
		return
	end

	if timeout < 0 then
		return
	end

	if type(recurring) ~= 'boolean' then
		return
	end

	if type(callback) ~= 'function' then
		if type(args) == 'function' then
			callback, args = args, callback
		else
			return
		end
	end

	if type(args) ~= 'table' then
		args = { arg = args }
	end

	counter = counter + 1

	-- FORK NOTE 3. The registrant's own word for this job, off the data table Cron already threads
	-- through and already writes id/interval/Halt/Pause/Resume into. Read here, never removed: the
	-- callback receives `args` and a name it passed in is its own to see.
	--
	-- UNNAMED IS ONE ROW, not 63. A per-counter label would be unique and say nothing, which is the
	-- shape the call-site version collapsed into under CET -- see fork note 3.
	local name = (type(args.name) == 'string' and args.name ~= '') and args.name or nil

	local timer = {
		id = counter,
		perfName = 'cron:' .. (name or 'unnamed'),
		callback = callback,
		recurring = recurring,
		timeout = timeout,
		active = true,
		delay = timeout,
		args = args,
	}

	if args.id == nil then
		args.id = timer.id
	end

	if args.interval == nil then
		args.interval = timer.timeout
	end

	if args.Halt == nil then
		args.Halt = Cron.Halt
	end

	if args.Pause == nil then
		args.Pause = Cron.Pause
	end

	if args.Resume == nil then
		args.Resume = Cron.Resume
	end

	table.insert(timers, timer)

	return timer.id
end

---@param timeout number
---@param callback function
---@param data
---@return any
function Cron.After(timeout, callback, data)
	return addTimer(timeout, false, callback, data)
end

---@param timeout number
---@param callback function
---@param data
---@return any
function Cron.Every(timeout, callback, data)
	return addTimer(timeout, true, callback, data)
end

---@param callback function
---@param data
---@return any
function Cron.NextTick(callback, data)
	return addTimer(0, false, callback, data)
end

---@param timerId any
---@return void
function Cron.Halt(timerId)
	if type(timerId) == 'table' then
		timerId = timerId.id
	end

	for i, timer in ipairs(timers) do
		if timer.id == timerId then
			table.remove(timers, i)
			break
		end
	end
end

---@param timerId any
---@return void
function Cron.Pause(timerId)
	if type(timerId) == 'table' then
		timerId = timerId.id
	end

	for _, timer in ipairs(timers) do
		if timer.id == timerId then
			timer.active = false
			break
		end
	end
end

---@param timerId any
---@return void
function Cron.Resume(timerId)
	if type(timerId) == 'table' then
		timerId = timerId.id
	end

	for _, timer in ipairs(timers) do
		if timer.id == timerId then
			timer.active = true
			break
		end
	end
end

---@param delta number
---@return void
function Cron.Update(delta)
	if #timers > 0 then
		-- BACKWARDS -- see NCN FORK note 1. Descending makes a removal shift only visited indices.
		for i = #timers, 1, -1 do
			local timer = timers[i]
			if timer and timer.active then
				timer.delay = timer.delay - delta

				if timer.delay <= 0 then
					if timer.recurring then
						timer.delay = timer.delay + timer.timeout
					else
						table.remove(timers, i)
					end

					-- GUARDED -- see NCN FORK note 2. A recurring timer that throws is HALTED, not
					-- retried: it would throw the same way next tick, 60 times a second.
					--
					-- TIMED -- see NCN FORK note 3. Perf.Wrap re-throws what it caught, so the outer
					-- pcall still sees the error and the halt behaviour above is unchanged.
					local ok, err = pcall(Perf.Wrap, timer.perfName, timer.callback, timer.args)
					if not ok then
						print('[NCN][cron] timer ' .. tostring(timer.id) .. ' threw and was halted: '
						      .. tostring(err))
						timer.active = false
					end
				end
			end
		end
	end
end

return Cron