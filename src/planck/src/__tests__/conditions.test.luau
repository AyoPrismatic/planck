--!strict
--!optimize 2

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local root = script.Parent.Parent

local Scheduler = require(root.Scheduler)
local conditions = require(root.conditions)

local isNot = conditions.isNot
local runOnce = conditions.runOnce
local timePassed = conditions.timePassed
local onEvent = conditions.onEvent

local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)

local describe = JestGlobals.describe
local expect = JestGlobals.expect
local test = JestGlobals.test

describe("conditions", function()
	test(
		"isNot forwards scheduler arguments, including trailing nils",
		function()
			local seen = 0
			local calls = 0
			local condition = isNot(function(...)
				seen = select("#", ...)
				return select(2, ...) ~= 42
			end)
			local function system()
				calls += 1
			end
			Scheduler.new(nil, 42, nil)
				:addSystem(system)
				:addRunCondition(system, condition)
				:runAll()
			expect(seen).toBe(3)
			expect(calls).toBe(1)
		end
	)

	test(
		"boxed onEvent conditions share one subscription and release on cleanup",
		function()
			local fire: ((...any) -> ...any)? = nil
			local disconnected = 0
			local function connect(callback: (...any) -> ...any)
				fire = callback
				return function()
					disconnected += 1
				end
			end
			local tuple: { unknown } = { onEvent(connect) }
			local calls = 0
			local function system()
				calls += 1
			end
			local scheduler = Scheduler.new()
				:addSystem({ system = system, runConditions = { tuple } })
				:addRunCondition(system, tuple)
			scheduler:runAll()
			expect(calls).toBe(0)
			local emit = assert(fire, "onEvent did not subscribe")
			emit()
			scheduler:runAll()
			expect(calls).toBe(1)
			scheduler:cleanup()
			expect(disconnected).toBe(1)
		end
	)

	test("isNot", function()
		expect.assertions(1)
		local function system()
			expect("Planckton!!!").toEqual(expect.anything())
		end

		local bool = false

		local function condition()
			return bool
		end

		local myScheduler = Scheduler.new()
			:addSystem(system)
			:addRunCondition(system, isNot(condition))

		myScheduler:runAll() -- Expect to run

		bool = true
		myScheduler:runAll() -- Expect to not run
	end)

	test("runOnce", function()
		expect.assertions(1)
		local function system()
			expect(true).toBe(true)
		end

		local myScheduler =
			Scheduler.new():addSystem(system):addRunCondition(system, runOnce())

		myScheduler:runAll() -- Expect to run
		myScheduler:runAll() -- Expect to not run
	end)

	test("timePassed", function()
		expect.assertions(3)
		local didRun = false
		local firstRun = false

		local function system()
			if firstRun then
				didRun = true
			end

			firstRun = true
		end

		local myScheduler = Scheduler.new()
			:addSystem(system)
			:addRunCondition(system, timePassed(1))

		myScheduler:runAll()
		expect(didRun).toBe(false)
		task.wait(0.5)

		myScheduler:runAll()
		expect(didRun).toBe(false)
		task.wait(0.5)

		myScheduler:runAll()
		expect(didRun).toBe(true)
	end)

	test("onEvent", function()
		expect.assertions(4)
		local didRun = false
		local bindableEvent = Instance.new("BindableEvent")

		local function system()
			didRun = true
		end

		local myScheduler = Scheduler.new():addSystem(system):addRunCondition(
			system,
			onEvent(bindableEvent, bindableEvent.Event)
		)

		myScheduler:runAll()
		expect(didRun).toBe(false)
		bindableEvent:Fire()
		task.wait()

		myScheduler:runAll()
		expect(didRun).toBe(true)
		didRun = false

		myScheduler:runAll()
		expect(didRun).toBe(false)
		bindableEvent:Fire()
		task.wait()

		myScheduler:runAll()
		expect(didRun).toBe(true)
	end)

	test("onEvent in SystemTable", function()
		expect.assertions(4)
		local didRun = false
		local bindableEvent = Instance.new("BindableEvent")

		local function system()
			didRun = true
		end

		local myScheduler = Scheduler.new():addSystem({
			system = system,
			runConditions = { onEvent(bindableEvent, bindableEvent.Event) },
		})

		myScheduler:runAll()
		expect(didRun).toBe(false)
		bindableEvent:Fire()
		task.wait()

		myScheduler:runAll()
		expect(didRun).toBe(true)
		didRun = false

		myScheduler:runAll()
		expect(didRun).toBe(false)
		bindableEvent:Fire()
		task.wait()

		myScheduler:runAll()
		expect(didRun).toBe(true)
	end)
end)
