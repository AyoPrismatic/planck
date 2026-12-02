--!nocheck
-- A/B bench, medians: BASE=<directory with another copy of src> vs src. From the repo root:
-- `BASE=<dir> lune run test/benches/review_bench [case filter]`. Offline, without native code.

local process = require("@lune/process")
local H = require("../harness")
H.env.server, H.env.client = true, true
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

local function load(dir)
	local packages = H.tree("Packages", "Packages")
	local planck = table.clone(H.require(H.tree(`{dir}/planck/src`, "Planck", packages)))
	H.env.client = false
	planck.jabby = H.require(H.tree(`{dir}/planck_jabby/src`, "PlanckJabby", packages))
	H.env.client = true
	return planck
end
local base, now = load(process.env.BASE or "src"), load("src")
local function none() end

local function scheduler_with(impl, systems, hooks)
	local scheduler = impl.Scheduler.new({}, {})
	for i = 1, hooks or 0 do
		scheduler:_addHook("SystemCall", function(info)
			return function()
				info.nextFn()
			end
		end)
	end
	for i = 1, 10 do
		local phase = impl.Phase.new(`phase {i}`)
		scheduler:insert(phase)
		for _ = 1, systems / 10 do
			scheduler:addSystem(function() end, phase)
		end
	end
	scheduler:runAll()
	return scheduler
end

H.bench(base, now, {
	{
		"planck: 100 systems in 10 phases, 100 frames",
		function(impl)
			return scheduler_with(impl, 100)
		end,
		function(_, scheduler)
			for _ = 1, 100 do
				scheduler:runAll()
			end
		end,
	},
	{
		"planck: the same with a SystemCall hook (Jabby)",
		function(impl)
			return scheduler_with(impl, 100, 1)
		end,
		function(_, scheduler)
			for _ = 1, 100 do
				scheduler:runAll()
			end
		end,
	},
	{
		"planck: the same with the Jabby plugin, 5 startup systems",
		function(impl)
			local scheduler = impl.Scheduler.new({}, {}):addPlugin(impl.jabby.new())
			for _ = 1, 5 do
				scheduler:addSystem(function() end, impl.Phase.Startup)
			end
			for _ = 1, 100 do
				scheduler:addSystem(function() end)
			end
			scheduler:runAll()
			return scheduler
		end,
		function(_, scheduler)
			for _ = 1, 100 do
				scheduler:runAll()
			end
		end,
	},
	{
		"planck: 50 empty phases, 100 frames",
		function(impl)
			local scheduler = impl.Scheduler.new()
			for i = 1, 50 do
				scheduler:insert(impl.Phase.new(`phase {i}`))
			end
			return scheduler
		end,
		function(_, scheduler)
			for _ = 1, 100 do
				scheduler:runAll()
			end
		end,
	},
	{
		"collect 5000 events",
		function(impl)
			local fire
			local has, collect = impl.onEvent(function(callback)
				fire = callback
				return none
			end)
			for i = 1, 5000 do
				fire(i)
			end
			has()
			return collect
		end,
		function(_, collect)
			local sum = 0
			for _, value in collect() do
				sum += value
			end
		end,
	},
}, 11)
