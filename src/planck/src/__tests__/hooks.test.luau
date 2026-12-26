--!strict
--!optimize 2

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local root = script.Parent.Parent

local Phase = require(root.Phase)
local Scheduler = require(root.Scheduler)
local matterHooks = require(ReplicatedStorage.Packages.PlanckMatterHooks)

local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)

local describe = JestGlobals.describe
local expect = JestGlobals.expect
local test = JestGlobals.test

-- The sibling Matter plugin uses 0.3's addHook spelling. Expose that
-- spelling only on these test schedulers while exercising the real hooks.
local function withMatterHooks()
	local scheduler = Scheduler.new(1, 2, 3)
	local bridge =
		scheduler :: typeof(scheduler) & { addHook: typeof(scheduler._addHook) }
	bridge.addHook = scheduler._addHook
	return scheduler:addPlugin(matterHooks.Plugin.new() :: any)
end

describe("topoRuntime", function()
	test("useDeltaTime", function()
		local useDeltaTime = matterHooks.useDeltaTime
		expect.assertions(1)

		local myPhase = Phase.new("myPhase")
		local myScheduler = withMatterHooks()
			:insert(myPhase)
			:addSystem(function()
				expect(useDeltaTime()).toBeTruthy()
			end, myPhase)

		myScheduler:runAll()
	end)

	test("useThrottle", function()
		local useThrottle = matterHooks.useThrottle
		expect.assertions(1)

		local myPhase = Phase.new("myPhase")
		local myScheduler = withMatterHooks()
			:insert(myPhase)
			:addSystem(function()
				if useThrottle(1) then
					expect(true).toBe(true)
				end
			end, myPhase)

		myScheduler:runAll()
	end)
end)
