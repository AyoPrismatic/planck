--!nocheck
-- Spec for Planck, Planck RunService and Planck Jabby. Run from the repo root after `wally install`:
-- `lune run test/spec` (optional arg: id filter, for example `jabby/`). The upstream Jest suites of
-- Planck run too, as `jest/...`, through a small shim with the matchers they use. Results: test/tests.json.

local fs = require("@lune/fs")
local H = require("./harness")
local test, known, eq, deepEq, throws = H.test, H.known, H.eq, H.deepEq, H.throws
local task = H.task

H.env.server, H.env.client = true, true
H.globals.os = table.clone(os)
local real_clock = os.clock
H.globals.os.clock = function()
	return H.scheduler.now + real_clock()
end
H.globals.wait = task.wait
function H.methods:Fire(...)
	H.fire(self.Event, ...)
end
local warnings = {}
H.globals.warn = function(...)
	table.insert(warnings, table.concat({ ... }, " "))
end
H.service("SharedTableRegistry", nil, {
	GetSharedTable = function()
		return {}
	end,
})
H.globals.SharedTable = {
	increment = function(t, key, by)
		t[key] = (t[key] or 0) + by
		return t[key] - by
	end,
}
H.globals.Enum = H.globals.Enum or {}
local RunService = H.services.RunService
local ReplicatedStorage = H.services.ReplicatedStorage

local packages = H.instance("Folder", "Packages", ReplicatedStorage)
local planck_node = H.tree("src/planck/src", "Planck", packages)
local Planck = H.require(planck_node)
local Scheduler, Phase, Pipeline = Planck.Scheduler, Planck.Phase, Planck.Pipeline

-- Upstream Jest suites ---------------------------------------------------------------------

local jest = {}
do
	local names, count, wanted = {}, 0, nil
	function jest.describe(name, fn)
		table.insert(names, name)
		fn()
		table.remove(names)
	end
	function jest.test(name, fn)
		test(`jest/{table.concat(names, "/")}/{name}`, function()
			count, wanted = 0, nil
			fn(nil, function() end)
			if wanted then
				eq(count, wanted, "assertions")
			end
			H.takeErrors() -- what Planck logs about the systems of the test
		end)
	end
	local ANYTHING = {}
	local function equal(actual, expected)
		if expected == ANYTHING then
			return eq(actual ~= nil, true)
		elseif type(expected) == "table" and expected.containing then
			return eq(string.find(tostring(actual), expected.containing, 1, true) ~= nil, true, tostring(actual))
		end
		return deepEq(actual, expected)
	end
	jest.expect = setmetatable({
		assertions = function(n)
			wanted = n
		end,
		anything = function()
			return ANYTHING
		end,
		stringContaining = function(text)
			return { containing = text }
		end,
	}, {
		__call = function(_, actual)
			count += 1
			return {
				toBe = function(expected)
					eq(actual, expected)
				end,
				toEqual = function(expected)
					equal(actual, expected)
				end,
				toBeTruthy = function()
					eq(not not actual, true)
				end,
				never = {
					toEqual = function(expected)
						eq(pcall(equal, actual, expected), false)
					end,
				},
			}
		end,
	})
end

local dev = H.instance("Folder", "DevPackages", ReplicatedStorage)
H.module("JestGlobals", dev, function()
	return jest
end)
do
	local tests = H.instance("Folder", "__tests__", planck_node)
	for _, name in { "Scheduler", "conditions", "systems" } do -- hooks.test needs Matter Hooks, which 0.2.0 doesn't ship
		H.require(H.module(name, tests, fs.readFile(`src/planck/src/__tests__/{name}.test.luau`)))
	end
end

-- Planck -------------------------------------------------------------------------------------

-- a scheduler, and a log that systems made with `log(name)` write to
local function logged(...)
	local log = {}
	local scheduler = Scheduler.new(...)
	return scheduler, log, function(name)
		return function()
			table.insert(log, name)
		end
	end
end
local function take(log)
	local copy = table.concat(log, " ")
	table.clear(log)
	return copy
end

test("planck/surface", function()
	for _, name in { "Phase", "Pipeline", "Scheduler", "isNot", "runOnce", "timePassed", "onEvent" } do
		eq(Planck[name] ~= nil, true, name)
	end
	eq(tostring(Phase.new("A")), "A")
	eq(tostring(Pipeline.new("B")), "B")
end)

test("planck/order", function()
	local scheduler, log, system = logged()
	local a, b, c, d = Phase.new("a"), Phase.new("b"), Phase.new("c"), Phase.new("d")
	local pipeline = Pipeline.new("p"):insert(c):insertBefore(b, c):insertAfter(d, b)
	scheduler:insert(a):insert(pipeline)
	scheduler:addSystem(system("default"))
	scheduler:addSystem(system("d"), d):addSystem(system("c"), c):addSystem(system("b"), b)
	scheduler:addSystems({ system("a1"), { system = system("a2"), name = "named" } }, a)
	scheduler:addSystem(system("startup"), Phase.Startup):addSystem(system("pre"), Phase.PreStartup)
	scheduler:runAll()
	eq(take(log), "pre startup a1 a2 b c d default")
	scheduler:runAll()
	eq(take(log), "a1 a2 b c d default")
	scheduler:run(pipeline)
	eq(take(log), "b c d")
	local e = Phase.new("e")
	scheduler:addSystem(system("e"), e)
	scheduler:insertBefore(e, a)
	local _ = e
end)

test("planck/events", function()
	local scheduler, log, system = logged("x")
	local a, b = Phase.new("a"), Phase.new("b")
	local bindable = H.instance("BindableEvent", "Go")
	scheduler:insert(a, bindable, "Event"):insert(b, bindable, "Event")
	scheduler:addSystem(system("a"), a):addSystem(system("b"), b)
	bindable:Fire()
	eq(take(log), "a b")
	scheduler:cleanup()
	bindable:Fire()
	eq(take(log), "")
	throws(function()
		scheduler:insert(a, bindable, 5)
	end)
end)

test("planck/errors-and-yields", function()
	local scheduler, log, system = logged()
	local errors = {}
	scheduler:_addHook("SystemError", function(info)
		table.insert(errors, info.error)
	end)
	scheduler:addSystem(function()
		error("boom")
	end)
	scheduler:addSystem(function()
		task.wait(1)
	end)
	scheduler:addSystem(system("last"))
	scheduler:runAll()
	scheduler:runAll()
	task.wait()
	H.takeErrors()
	eq(take(log), "last last")
	eq(#errors, 4)
	eq(string.find(errors[1], "boom", 1, true) ~= nil and string.find(errors[2], "System yielded", 1, true) ~= nil, true)
end)

test("planck/hooks", function()
	local scheduler, log = logged(1, 2)
	local function hook(name)
		scheduler:_addHook(name, function(info)
			table.insert(log, name)
			eq(type(info.nextFn), "function")
			return function()
				table.insert(log, `{name}(`)
				info.nextFn()
				table.insert(log, ")")
			end
		end)
	end
	for _, name in { "SystemCall", "InnerSystemCall", "OuterSystemCall" } do
		hook(name)
	end
	for _, name in { "SystemAdd", "SystemRemove", "PhaseAdd", "PhaseBegan" } do
		scheduler:_addHook(name, function()
			table.insert(log, name)
		end)
	end
	local function system(...)
		table.insert(log, table.concat({ ... }, ","))
	end
	local phase = Phase.new("a")
	scheduler:insert(phase):addSystem(system, phase)
	eq(take(log), "PhaseAdd SystemAdd")
	scheduler:run(Phase.Startup)
	take(log)
	scheduler:run(phase)
	eq(take(log), "PhaseBegan OuterSystemCall OuterSystemCall( InnerSystemCall InnerSystemCall( SystemCall SystemCall( 1,2 ) ) )")
	scheduler:removeSystem(system)
	eq(take(log), "SystemRemove")
end)

test("planck/bug/phase-inserted-after-its-systems", function()
	local scheduler, log, system = logged()
	local a, b, c = Phase.new("a"), Phase.new("b"), Phase.new("c")
	scheduler:addSystem(system("a"), a):addSystem(system("b"), b):addSystem(system("c"), c)
	scheduler:insert(a):insertAfter(b, a):insertBefore(c, a)
	scheduler:runAll()
	eq(take(log), "c a b")
end)

test("planck/bug/same-named-events", function()
	local scheduler, log, system = logged()
	local a, b = Phase.new("a"), Phase.new("b")
	local one, two = H.instance("BindableEvent", "Event"), H.instance("BindableEvent", "Event")
	scheduler:insert(a, one, "Event"):insert(b, two, "Event")
	scheduler:addSystem(system("a"), a):addSystem(system("b"), b)
	one:Fire()
	eq(take(log), "a")
	two:Fire()
	eq(take(log), "b")
	scheduler:cleanup()
	two:Fire()
	eq(take(log), "")
end)

test("planck/bug/replace-keeps-the-run-conditions", function()
	local scheduler, log, system = logged()
	local old, new, allowed = system("old"), system("new"), false
	scheduler:addSystem(old):addRunCondition(old, function()
		return allowed
	end)
	scheduler:replaceSystem(old, new)
	scheduler:runAll()
	eq(take(log), "")
	allowed = true
	scheduler:runAll()
	eq(take(log), "new")
end)

test("planck/bug/system-tables", function()
	local scheduler, log, system = logged()
	local bindable = H.instance("BindableEvent", "E")
	local connected = bindable.Event
	local info = { system = system("a"), runConditions = { (Planck.onEvent(bindable, bindable.Event)) } }
	scheduler:addSystem(info)
	bindable:Fire()
	scheduler:run(info)
	eq(take(log), "a")
	eq(#connected.list, 1)
	scheduler:removeSystem(info)
	eq(#connected.list, 0, "condition cleaned up")
end)

test("planck/bug/system-removes-itself", function()
	local scheduler, log, system = logged()
	local function once()
		table.insert(log, "once")
		scheduler:removeSystem(once)
	end
	scheduler:addSystem(once):addSystem(system("next"))
	scheduler:runAll()
	eq(take(log), "once next")
	scheduler:runAll()
	eq(take(log), "next")
end)

test("planck/bug/run-inside-a-system", function()
	local scheduler, log, system = logged()
	local inner = Phase.new("inner")
	scheduler:addSystem(system("inner"), inner)
	scheduler:addSystem(function()
		scheduler:run(inner)
		table.insert(log, "outer")
	end)
	scheduler:runAll()
	eq(take(log), "inner outer")
end)

test("planck/bug/same-error-twice", function()
	local scheduler = logged()
	scheduler:addSystem(function()
		error("boom")
	end)
	for _ = 1, 3 do
		scheduler:runAll()
	end
	task.wait()
	eq(#H.takeErrors(), 1)
	task.wait(11)
	scheduler:runAll()
	task.wait()
	eq(#H.takeErrors(), 1)
end)

test("planck/bug/circular-event-group", function()
	local scheduler = logged()
	local a, b = Phase.new("a"), Phase.new("b")
	local bindable = H.instance("BindableEvent", "Circle")
	scheduler:insert(a, bindable, "Event"):insert(b, bindable, "Event"):insertAfter(a, b)
	bindable:Fire()
	task.wait()
	local errors = H.takeErrors()
	eq(#errors, 1)
	throws(function()
		scheduler:runAll()
	end, "circular dependency")
end)

test("planck/on-event-keeps-nil-arguments", function()
	local bindable = H.instance("BindableEvent", "Nils")
	local has, collect = Planck.onEvent(bindable, "Event")
	bindable:Fire(nil, 2, nil)
	bindable:Fire("b")
	eq(has(), true)
	local seen = {}
	for n, a, b in collect() do
		table.insert(seen, { n, a == nil, b == 2 })
	end
	deepEq(seen, { { 1, true, true }, { 2, false, false } })
	eq(has(), false)
end)

test("planck/many-events-are-collected-in-order", function()
	local bindable = H.instance("BindableEvent", "Many")
	local has, collect = Planck.onEvent(bindable, "Event")
	for i = 1, 50 do
		bindable:Fire(i)
	end
	eq(has(), true)
	local sum = 0
	for n, value in collect() do
		eq(n, value)
		sum += value
		if n == 20 then
			break
		end
	end
	eq(has(), false)
	for _ in collect() do
		sum += 1000
	end
	eq(sum, 210, "what is left is dropped by the next check")
end)

-- RunService plugin ------------------------------------------------------------------------------

local runservice_node = H.tree("src/planck_runservice/src", "PlanckRunService", packages)
local PlanckRunService = H.require(runservice_node)

test("runservice/phases-run-on-their-events", function()
	local scheduler, log, system = logged()
	scheduler:addPlugin(PlanckRunService.Plugin.new())
	for _, name in { "PreRender", "PreAnimation", "PreSimulation", "PostSimulation", "First", "PreUpdate", "Update", "PostUpdate", "Last" } do
		scheduler:addSystem(system(name), PlanckRunService.Phases[name])
	end
	scheduler:addSystem(system("default"))
	for _, event in { "PreRender", "PreAnimation", "PreSimulation", "PostSimulation" } do
		H.fire(RunService[event], 1 / 60)
		eq(take(log), event)
	end
	H.fire(RunService.Heartbeat, 1 / 60)
	eq(take(log), "First PreUpdate Update default PostUpdate Last")
	scheduler:cleanup()
	H.fire(RunService.Heartbeat, 1 / 60)
	eq(take(log), "")
end)

-- Jabby plugin, with the real Jabby ------------------------------------------------------------

local jabby_packages = H.tree("Packages", "JabbyPackages", ReplicatedStorage)
H.globals.debug = table.clone(H.globals.debug)
H.globals.debug.setmemorycategory, H.globals.debug.resetmemorycategory = function() end, function() end
H.env.server, H.env.client = true, false
local PlanckJabby = H.require(H.tree("src/planck_jabby/src", "PlanckJabby", jabby_packages))
local Jabby = H.require(jabby_packages.Jabby)
H.env.server, H.env.client = true, true
local jabby_node = jabby_packages._Index["ayoprismatic_jabby@1.0.0"].jabby
local public = H.require(jabby_node.server.public)

local function debugged()
	local scheduler, log, system = logged()
	scheduler:addPlugin(PlanckJabby.new())
	return scheduler, public[#public], log, system
end
local function names(jabby_scheduler)
	local list = {}
	for _, data in jabby_scheduler.system_data do
		table.insert(list, `{data.name}:{data.phase}{if data.paused then " paused" else ""}`)
	end
	table.sort(list)
	return table.concat(list, ", ")
end

test("jabby/systems-are-listed", function()
	local scheduler, jabby, log, system = debugged()
	eq(jabby.class_name, "Scheduler")
	eq(string.match(jabby.name, "^Planck") ~= nil, true)
	local phase = Phase.new("phase")
	local a = { system = system("a"), name = "a" }
	scheduler:insert(phase):addSystem(a, phase):addSystem({ system = system("b"), name = "b" })
	eq(names(jabby), "a:phase, b:Default")
	scheduler:runAll()
	eq(take(log), "a b")
	local frames = 0
	for _, list in jabby.system_frames do
		frames += #list
	end
	eq(frames, 2)
	local function replacement() end
	scheduler:replaceSystem(a, replacement)
	eq(string.find(names(jabby), "replacement:phase", 1, true) ~= nil, true, names(jabby))
	scheduler:removeSystem(replacement)
	eq(names(jabby), "b:Default")
end)

test("jabby/systems-added-before-the-plugin", function()
	local scheduler, log, system = logged()
	scheduler:addSystem({ system = system("early"), name = "early" })
	scheduler:addPlugin(PlanckJabby.new())
	eq(names(public[#public]), "early:Default")
	scheduler:runAll()
	eq(take(log), "early")
end)

test("jabby/pausing", function()
	local scheduler, jabby, log, system = debugged()
	scheduler:addSystem({ system = system("a"), name = "a" })
	scheduler:runAll()
	local id = next(jabby.system_data)
	jabby:set_system_data(id, { paused = true })
	scheduler:runAll()
	eq(take(log), "a")
	jabby:set_system_data(id, { paused = false })
	scheduler:runAll()
	eq(take(log), "a")
end)

test("jabby/startup-systems-are-shown-as-paused", function()
	local scheduler, jabby, log, system = debugged()
	scheduler:addSystem({ system = system("start"), name = "start" }, Phase.Startup)
	scheduler:addSystem({ system = system("a"), name = "a" })
	scheduler:runAll()
	scheduler:runAll()
	eq(take(log), "start a a")
	eq(names(jabby), "a:Default, start:Startup paused")
end)

test("jabby/errors-are-reported", function()
	local scheduler, jabby = debugged()
	scheduler:addSystem(function()
		error("boom")
	end)
	scheduler:runAll()
	task.wait()
	eq(#H.takeErrors(), 1)
	eq(#select(2, next(jabby.system_frames)), 1)
end)

known("jabby/bug/startup-systems-are-paused-once", "upstream bug: they are marked as changed again on every call of every system", function()
	local scheduler, jabby, _, system = debugged()
	scheduler:addSystem(system("start"), Phase.Startup):addSystem(system("a"))
	scheduler:runAll()
	scheduler:runAll()
	table.clear(jabby.system_data_updated)
	scheduler:runAll()
	eq(next(jabby.system_data_updated), nil)
end)

known("jabby/bug/system-removes-itself", "upstream bug: the startup check runs with an id that is gone", function()
	local scheduler, _, log, system = debugged()
	local function once()
		scheduler:removeSystem(once)
	end
	scheduler:addSystem(once, Phase.Startup):addSystem(system("a"))
	scheduler:runAll()
	scheduler:runAll()
	task.wait()
	eq(#H.takeErrors(), 0)
	eq(take(log), "a a")
end)

H.finish("test/tests.json")
