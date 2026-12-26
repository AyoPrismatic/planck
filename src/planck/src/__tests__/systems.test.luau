--!strict
--!optimize 2

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local root = script.Parent.Parent

local Phase = require(root.Phase)
local Scheduler = require(root.Scheduler)

local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)

local describe = JestGlobals.describe
local expect = JestGlobals.expect
local test = JestGlobals.test

describe("systems", function()
	test("add", function()
		expect.assertions(1)

		local myPhase = Phase.new("myPhase")
		local myScheduler = Scheduler.new(1, 2, 3)
			:insert(myPhase)
			:addSystem(function(...)
				expect({ ... }).toEqual({ 1, 2, 3 })
			end, myPhase)

		myScheduler:runAll()
	end)

	test("edit", function()
		expect.assertions(2)

		local function systemA(...)
			expect({ ... }).toEqual({ 1, 2, 3 })
		end

		local myPhase = Phase.new("myPhase")
		local myScheduler =
			Scheduler.new(1, 2, 3):insert(myPhase):addSystem(systemA, myPhase)

		myScheduler:runAll()

		local otherPhase = Phase.new()
		myScheduler:insert(otherPhase)

		myScheduler:editSystem(systemA, otherPhase)
		myScheduler:run(otherPhase)

		-- Expect nothing to run here
		myScheduler:run(myPhase)
	end)

	test("remove", function()
		expect.assertions(1)

		local function systemA(...)
			expect({ ... }).toEqual({ 1, 2, 3 })
		end

		local myPhase = Phase.new("myPhase")
		local myScheduler =
			Scheduler.new(1, 2, 3):insert(myPhase):addSystem(systemA, myPhase)

		myScheduler:runAll()

		myScheduler:removeSystem(systemA)
		myScheduler:runAll() -- Expect nothing here
	end)

	test("replace", function()
		expect.assertions(3)

		local function systemA(...)
			expect({ ... }).toEqual({ 1, 2, 3 })
		end

		local function systemB(...)
			-- FUTURE: Use Jest.spyOn
			expect(true).toBe(true)
			expect({ ... }).toEqual({ 1, 2, 3 })
		end

		local myPhase = Phase.new("myPhase")
		local myScheduler =
			Scheduler.new(1, 2, 3):insert(myPhase):addSystem(systemA, myPhase)

		myScheduler:runAll()

		myScheduler:replaceSystem(systemA, systemB)
		myScheduler:runAll()
	end)

	test("system table", function()
		expect.assertions(1)

		local myPhase = Phase.new("myPhase")

		local system: Scheduler.System = {
			system = function(...)
				expect({ ... }).toEqual({ 1, 2, 3 })
			end,
			phase = myPhase,
		}

		local myScheduler =
			Scheduler.new(1, 2, 3):insert(myPhase):addSystem(system)

		myScheduler:run(myPhase)
	end)

	test("run condition", function()
		expect.assertions(1)

		local bool = true

		local system = function(...)
			expect({ ... }).toEqual({ 1, 2, 3 })
		end

		local myPhase = Phase.new("myPhase")
		local myScheduler = Scheduler.new(1, 2, 3)
			:insert(myPhase)
			:addSystem(system, myPhase)
			:addRunCondition(system, function()
				return bool
			end)

		myScheduler:runAll()

		bool = false
		myScheduler:runAll() -- Expect system to not run
	end)

	test("multiple run conditions", function()
		expect.assertions(1)

		local firstCondition = true
		local secondCondition = true

		local system = function(...)
			expect({ ... }).toEqual({ 1, 2, 3 })
		end

		local myPhase = Phase.new("myPhase")
		local myScheduler = Scheduler.new(1, 2, 3)
			:insert(myPhase)
			:addSystem(system, myPhase)
			:addRunCondition(system, function()
				return firstCondition
			end)
			:addRunCondition(system, function()
				return secondCondition
			end)

		firstCondition = false
		myScheduler:runAll()

		firstCondition = true
		secondCondition = false
		myScheduler:runAll()

		firstCondition = false
		secondCondition = false
		myScheduler:runAll()

		firstCondition = true
		secondCondition = true
		myScheduler:runAll() -- Expect to run
	end)

	test("yield", function()
		expect.assertions(1)

		local system = function()
			task.wait(5)
		end

		local myPhase = Phase.new("myPhase")
		local myScheduler =
			Scheduler.new(1, 2, 3):insert(myPhase):addSystem(system, myPhase)

		local err

		(myScheduler :: any):_addHook(
			(myScheduler :: any).Hooks.SystemError,
			function(args)
				err = args.error
			end
		)

		myScheduler:runAll()
		expect(err).toEqual(expect.stringContaining("System yielded"))
	end)

	-- assert outside the systems: Planck catches what a system throws
	describe("dispatch", function()
		test("a dead coroutine error from a system never retries it", function()
			local dead = coroutine.create(function() end)
			coroutine.resume(dead)
			local _, message = coroutine.resume(dead)
			local calls = 0
			local function fail()
				calls += 1
				error(message, 0)
			end

			Scheduler.new():addSystem(fail):run(fail)
			expect(calls).toBe(1)
		end)

		test("runner is kept after an error, replaced after a yield", function()
			local threads = {}
			local function record()
				table.insert(threads, coroutine.running())
			end

			local myScheduler = Scheduler.new():addSystems({
				function()
					record()
				end,
				function()
					record()
					error("expected by the test")
				end,
				function()
					record()
					coroutine.yield()
				end,
				function()
					record()
				end,
			})

			myScheduler:runAll()
			myScheduler:runAll()

			local first, second, third = threads[1], threads[4], threads[8]
			expect(threads).toEqual({
				first,
				first,
				first,
				second,
				second,
				second,
				second,
				third,
			})
			expect(first).never.toEqual(second)
			expect(second).never.toEqual(third)
			expect(coroutine.status(first)).toBe("dead")
		end)

		test("a nested run catches only its own error", function()
			local myScheduler = Scheduler.new()
			local depth, returned = 0, {}
			local function recurse()
				depth += 1
				local mine = depth
				if mine == 3 then
					error("expected by the test")
				end
				myScheduler:run(recurse)
				table.insert(returned, mine)
			end

			myScheduler:addSystem(recurse):run(recurse)
			expect(returned).toEqual({ 2, 1 })

			depth, returned = 0, {}
			myScheduler:run(recurse)
			expect(returned).toEqual({ 2, 1 })
		end)

		test("nil and missing arguments keep their count and places", function()
			local cases: { { n: number, [number]: number? } } =
				{ { n = 0 }, { n = 2 }, { n = 3, [2] = 2 } }
			for _, args in cases do
				local seen = {}
				local myScheduler = Scheduler.new(table.unpack(args, 1, args.n))
				local function inner(...)
					table.insert(seen, table.pack(...))
				end
				local function outer(...)
					myScheduler:run(inner)
					table.insert(seen, table.pack(...))
				end

				myScheduler:addSystems({ inner, outer }):run(outer):run(outer)

				expect(seen).toEqual({ args, args, args, args })
			end
		end)

		test("a late PhaseBegan hook sees an empty phase that ran", function()
			local order = {}
			local myPhase = Phase.new("myPhase")
			local myScheduler: any = Scheduler.new():insert(myPhase)
			myScheduler:run(myPhase)

			myScheduler:_addHook(myScheduler.Hooks.PhaseBegan, function(info)
				if info.phase == myPhase then
					table.insert(order, "began")
				end
			end)

			myScheduler:run(myPhase)
			myScheduler:addSystem(function()
				table.insert(order, "system")
			end, myPhase)
			myScheduler:run(myPhase)

			expect(order).toEqual({ "began", "began", "system" })
		end)
	end)
end)
