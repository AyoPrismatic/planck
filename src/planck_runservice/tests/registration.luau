--!strict
--!optimize 2

-- What Plugin:build registers. Run from the repo root after `wally install`:
-- `lune run src/planck_runservice/tests/registration`

local H = require("../../../test/harness")
local test, eq = H.test, H.eq

local RunService = H.services.RunService
local packages = H.instance("Folder", "Packages", H.services.ReplicatedStorage)
local Planck = H.require(H.tree("src/planck/src", "Planck", packages))
local PlanckRunService =
	H.require(H.tree("src/planck_runservice/src", "PlanckRunService", packages))
local Pipelines, Phases = PlanckRunService.Pipelines, PlanckRunService.Phases
local events = {
	"PreRender",
	"PreAnimation",
	"PreSimulation",
	"PostSimulation",
	"Heartbeat",
}

-- a real scheduler that logs, in order, what build calls on it
local function spied()
	local scheduler, calls = Planck.Scheduler.new(), {}
	for _, method in { "insert", "_setDefaultPipeline" } do
		local real = scheduler[method]
		scheduler[method] = function(self, ...)
			table.insert(calls, { method, ... })
			return real(self, ...)
		end
	end
	return scheduler, calls
end

local function registers()
	local scheduler, calls = spied()
	scheduler:addPlugin(PlanckRunService.Plugin.new())

	local expected = {}
	for _, event in events do
		table.insert(
			expected,
			{ "insert", Pipelines[event], RunService, event }
		)
	end
	table.insert(
		expected,
		{ "_setDefaultPipeline", Pipelines.Heartbeat, Phases.Update }
	)

	eq(#calls, #expected, "calls")
	for i, call in expected do
		eq(#calls[i], #call, `length of call {i}`)
		for j, value in call do
			eq(calls[i][j], value, `call {i}, value {j}`)
		end
	end
	return scheduler, calls
end

-- H.test's xpcall wrapper infers one result, so each test returns nil.
test("runservice/registration/bindings-in-order", function()
	local scheduler = registers()
	scheduler:cleanup()
	return nil
end)

test("runservice/registration/added-twice-registers-nothing", function()
	local scheduler, calls = registers()
	table.clear(calls)
	scheduler:addPlugin(PlanckRunService.Plugin.new())
	eq(#calls, 0, "calls of the second build")
	for _, event in events do
		eq(#RunService[event].list, 1, `{event} connections`)
	end
	scheduler:cleanup()
	for _, event in events do
		eq(#RunService[event].list, 0, `{event} after cleanup`)
	end
	return nil
end)

local original = table.clone(Pipelines)
test("runservice/registration/pipelines-are-read-when-built", function()
	for _, event in events do
		Pipelines[event] = Planck.Pipeline.new(`Replaced{event}`)
	end
	Pipelines.Heartbeat:insert(Phases.Update) -- the default phase has to be in the default pipeline
	local scheduler = registers()
	scheduler:cleanup()
	return nil
end)
for event, pipeline in original do
	Pipelines[event] = pipeline
end

H.finish()
