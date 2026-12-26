--!strict
--!optimize 2

-- REngine loopback with the repository's default.project.json.
-- Use --harness src/planck_runservice/tests/runservice-engine.luau
-- and require "PASS RunService" on both the server and the client.

local function check(ctx: { Side: string, Advance: (number) -> () })
	local packages = game:GetService("ReplicatedStorage").Packages
	local Planck = require(packages.Planck)
	local RunServicePlugin = require(packages.PlanckRunService)
	local runService = game:GetService("RunService")
	local scheduler = Planck.Scheduler.new()
	local first = RunServicePlugin.Plugin.new()
	local duplicate = RunServicePlugin.Plugin.new()
	scheduler:addPlugin(first):addPlugin(duplicate)

	local observed: { string } = {}
	local deltas: { number } = {}
	local phases = RunServicePlugin.Phases
	local function track(name: string, phase: Planck.Phase?)
		scheduler:addSystem(function()
			table.insert(observed, name)
			if not phase then
				table.insert(deltas, scheduler:getDeltaTime())
			end
		end, phase)
	end

	track("render", phases.PreRender)
	track("animation", phases.PreAnimation)
	track("pre", phases.PreSimulation)
	track("post", phases.PostSimulation)
	track("first", phases.First)
	track("before", phases.PreUpdate)
	track("update", phases.Update)
	track("default", nil)
	track("after", phases.PostUpdate)
	track("last", phases.Last)

	ctx.Advance(0.2)
	local client = runService:IsClient()
	assert(client == (ctx.Side == "client"), "unexpected RunService side")
	local frame = {
		"animation",
		"pre",
		"post",
		"first",
		"before",
		"update",
		"default",
		"after",
		"last",
	}
	if client then
		table.insert(frame, "render")
	end
	assert(
		#deltas >= 2 and deltas[1] == 0 and deltas[2] > 0,
		"invalid system delta"
	)
	-- Advance can return between PostSimulation and Heartbeat.
	for index, name in observed do
		assert(
			name == frame[(index - 1) % #frame + 1],
			`unexpected {name} at {index}`
		)
	end
	scheduler:cleanup()
	table.clear(observed)
	ctx.Advance(0.1)
	assert(#observed == 0, "still connected")
	print("PASS RunService", ctx.Side, #deltas)
end

return { Server = check, Client = check }
