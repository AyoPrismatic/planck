--!strict
--!optimize 2

-- The plugin's SystemCall hook: its cached wrapper, startup systems and pausing. From the repo root:
-- `lune run src/planck_jabby/test/system_call.spec` (SRC=<another copy of src> to compare).

local process = require("@lune/process")
local H = require("../../../test/harness")
-- The shared harness ignores a successful test's return values.
local test = H.test :: (string, () -> ()) -> ()
local eq = H.eq

H.globals.os = table.clone(os)
H.globals.os.clock = function()
	return H.scheduler.now + os.clock()
end
H.globals.debug = table.clone(H.globals.debug)
H.globals.debug.setmemorycategory, H.globals.debug.resetmemorycategory =
	function() end, function() end
H.service("SharedTableRegistry", nil, {
	GetSharedTable = function()
		return {}
	end,
})
H.globals.SharedTable = {
	increment = function(t: { [string]: number }, key: string, by: number)
		t[key] = (t[key] or 0) + by
		return t[key] - by
	end,
}

local src = process.env.SRC or "src"
local packages = H.tree("Packages", "Packages", H.services.ReplicatedStorage)
H.env.server, H.env.client = true, true
local Planck = H.require(H.tree(`{src}/planck/src`, "Planck", packages))
H.env.client = false
local PlanckJabby =
	H.require(H.tree(`{src}/planck_jabby/src`, "PlanckJabby", packages))
H.env.client = true
local public =
	H.require(packages._Index["ayoprismatic_jabby@1.0.0"].jabby.server.public)
local Scheduler, Phase = Planck.Scheduler, Planck.Phase

type Run = () -> ()
type Call = { nextFn: Run }
type Hook = (Call) -> Run
type Log = { string }

-- a scheduler with the plugin. `before` is a SystemCall hook that runs ahead of it, and
-- `wrappers` has what the plugin returned for each call
local function setup(before: ((Log) -> Hook)?)
	local log: Log = {}
	local wrappers: { Run } = {}
	local scheduler = Scheduler.new()
	if before then
		scheduler:_addHook("SystemCall", before(log))
	end
	scheduler:addPlugin(PlanckJabby.new())
	scheduler:_addHook("SystemCall", function(info: Call)
		table.insert(wrappers, info.nextFn)
		return info.nextFn
	end)
	return scheduler,
		public[#public],
		log,
		wrappers,
		function(name: string)
			return function()
				table.insert(log, name)
			end
		end
end
local function take(log: Log)
	local copy = table.concat(log, " ")
	table.clear(log)
	return copy
end
local function names(jabby: {
	system_data: { [number]: { name: string, phase: string?, paused: boolean } },
})
	local list = {}
	for _, data in jabby.system_data do
		table.insert(
			list,
			`{data.name}:{data.phase}{if data.paused then " paused" else ""}`
		)
	end
	table.sort(list)
	return table.concat(list, ", ")
end
local function frames(jabby: { system_frames: { [number]: { unknown } } })
	local count = 0
	for _, list in jabby.system_frames do
		count += #list
	end
	return count
end

test("jabby/call/the-wrapper-is-reused", function()
	local scheduler, jabby, log, wrappers, system = setup()
	local a = system("a")
	scheduler:addSystem({ system = a, name = "a" })
	scheduler:runAll()
	scheduler:runAll()
	eq(wrappers[2], wrappers[1], "second call")
	local id = next(jabby.system_data)
	jabby:set_system_data(id, { paused = true }) -- a cached wrapper still obeys the pause
	scheduler:runAll()
	jabby:set_system_data(id, { paused = false })
	scheduler:runAll()
	eq(wrappers[4], wrappers[1], "after a pause")
	eq(take(log), "a a a")
	eq(frames(jabby), 3)
	scheduler:replaceSystem(a, system("b")) -- and it doesn't hold the old function
	scheduler:runAll()
	eq(take(log), "b")
end)

test("jabby/call/a-new-nextFn-gets-a-new-wrapper", function()
	local which = "x"
	local made: { [string]: Run } = {}
	local scheduler, _, log, wrappers, system = setup(function(events)
		return function(info)
			local nextFn, tag = info.nextFn, which
			made[tag] = made[tag]
				or function()
					table.insert(events, tag)
					nextFn()
				end
			return made[tag]
		end
	end)
	scheduler:addSystem(system("a"))
	scheduler:runAll()
	scheduler:runAll()
	which = "y"
	scheduler:runAll()
	scheduler:runAll()
	which = "x"
	scheduler:runAll()
	eq(take(log), "x a x a y a y a x a")
	eq(wrappers[2], wrappers[1], "same nextFn")
	eq(wrappers[3] ~= wrappers[2], true, "new nextFn")
	eq(wrappers[4], wrappers[3], "same nextFn again")
	wrappers[3]() -- a held wrapper keeps its own callback after the cache changes
	eq(take(log), "y a")
end)

test("jabby/call/a-new-phase-gets-a-new-wrapper", function()
	local scheduler, jabby, log, wrappers, system = setup()
	local other = Phase.new("other")
	local a = system("a")
	scheduler:insert(other):addSystem({ system = a, name = "a" }, other)
	scheduler:runSystem(a) -- unlike run() it leaves the startup phases to run
	scheduler:editSystem(a, Phase.Startup)
	scheduler:runAll()
	eq(#wrappers, 2)
	eq(wrappers[2] ~= wrappers[1], true, "moved to Startup")
	eq(names(jabby), "a:Startup paused")
	scheduler:editSystem(a, other)
	eq(names(jabby), "a:other")
	scheduler:runAll()
	scheduler:runAll()
	eq(wrappers[3] ~= wrappers[2], true, "moved back")
	eq(wrappers[4], wrappers[3])
	eq(names(jabby), "a:other")
	eq(take(log), "a a a a")
end)

test("jabby/call/startup-moves-during-its-own-call", function()
	local scheduler, jabby, log = setup()
	local other = Phase.new("other")
	local function start()
		if #log == 0 then
			scheduler:editSystem(start, other)
		end
		table.insert(log, "ran")
	end
	scheduler
		:insert(other)
		:addSystem({ system = start, name = "start" }, Phase.Startup)
	scheduler:runSystem(start)
	eq(names(jabby), "start:other")
	scheduler:runSystem(start)
	eq(take(log), "ran ran")
	eq(frames(jabby), 2)
end)

test("jabby/call/a-startup-system-run-by-hand-is-paused-again", function()
	local scheduler, jabby, log, wrappers, system = setup()
	local start = system("start")
	scheduler:addSystem({ system = start, name = "start" }, Phase.Startup)
	scheduler:runAll()
	scheduler:run(start)
	eq(wrappers[2], wrappers[1])
	eq(names(jabby), "start:Startup paused")
	eq(take(log), "start start")
	eq(frames(jabby), 2)
end)

test("jabby/call/a-pause-by-the-user-is-not-lifted", function()
	local scheduler, jabby, log, _, system = setup()
	local other = Phase.new("other")
	local start = system("start")
	scheduler
		:insert(other)
		:addSystem({ system = start, name = "start" }, Phase.Startup)
	local id = next(jabby.system_data)
	jabby:set_system_data(id, { paused = true })
	scheduler:runAll()
	scheduler:run(start)
	scheduler:editSystem(start, other)
	scheduler:runAll()
	eq(names(jabby), "start:other paused")
	eq(take(log), "")
	jabby:set_system_data(id, { paused = false })
	scheduler:runAll()
	eq(take(log), "start")
end)

test("jabby/call/removal-before-the-plugin-hook", function()
	local scheduler = Scheduler.new()
	local called = 0
	local function system()
		called += 1
	end
	scheduler:_addHook("SystemCall", function(info: Call)
		scheduler:removeSystem(system)
		return info.nextFn
	end)
	scheduler:addPlugin(PlanckJabby.new())
	local jabby = public[#public]
	scheduler:addSystem(system)
	scheduler:runAll()
	eq(called, 1)
	eq(names(jabby), "")
	eq(frames(jabby), 0)
end)

local function checkRemoved(phase: unknown)
	local pending: Run? = nil
	local scheduler, jabby, log, _, system = setup()
	scheduler:_addHook(
		"SystemCall",
		function(info: Call) -- holds the first call back
			if pending then
				return info.nextFn
			end
			pending = info.nextFn
			return function() end
		end
	)
	local a = system("a")
	if phase ~= Phase.Startup then
		scheduler:insert(phase)
	end
	scheduler:addSystem({ system = a, name = "a" }, phase)
	scheduler:runAll()
	eq(names(jabby), `a:{phase}`, "not paused before it ran")
	local resume = assert(pending, "expected the hook to capture a wrapper")
	scheduler:removeSystem(a)
	resume()
	eq(take(log), "a")
	eq(names(jabby), "")
	scheduler:addSystem({ system = a, name = "a" })
	resume() -- it belongs to the removed entry, not to this one
	eq(take(log), "a")
	eq(names(jabby), "a:Default")
	eq(frames(jabby), 0)
end

for _, phase in { Phase.Startup, Phase.new("ordinary") } do
	test(`jabby/call/pending-after-removal/{phase}`, function()
		checkRemoved(phase)
	end)
end

H.finish(nil)
