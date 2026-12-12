local Jabby = require(script.Parent.Jabby)

type SystemInfo = {
	name: string,
	phase: any,
	system: (...any) -> ...any,
}

type HookArgs = {
	scheduler: any,
	system: SystemInfo,
	nextFn: (...any) -> ...any,
}

type SystemsAddRemove = {
	scheduler: any,
	system: SystemInfo,
}

type SystemsReplace = {
	scheduler: any,
	new: SystemInfo,
	old: SystemInfo,
}

local Plugin = {}
Plugin.__index = Plugin

local n = 0

function Plugin:build(scheduler: any)
	n += 1

	local identifier = n > 1 and ` #{n}` or ""
	local name = `Planck{identifier}`

	local jabbyScheduler = Jabby.scheduler.create()

	local systemToId = {}
	-- what the SystemCall hook returned for a system, and for what
	local runs: { [number]: { nextFn: any, phase: any, run: () -> () } } = {}
	-- startup systems that this plugin shows as paused because they ran
	local finished: { [number]: true } = {}
	-- the pipeline and phases that the scheduler runs once
	local startupPhases = scheduler._runsOnce or {}

	local function forget(id: number)
		jabbyScheduler:remove_system(id)
		runs[id] = nil
		finished[id] = nil
	end

	for systemFn, systemInfo in scheduler._systemInfo do
		local id = jabbyScheduler:register_system({
			name = systemInfo.name,
			phase = tostring(systemInfo.phase),
		})

		systemToId[systemFn] = id
	end

	scheduler:_addHook(
		scheduler.Hooks.SystemAdd,
		function(info: SystemsAddRemove)
			local added = systemToId[info.system.system]
			if added then
				forget(added)
			end

			local id = jabbyScheduler:register_system({
				name = info.system.name,
				phase = tostring(info.system.phase),
			})

			systemToId[info.system.system] = id
		end
	)

	scheduler:_addHook(
		scheduler.Hooks.SystemRemove,
		function(info: SystemsAddRemove)
			forget(systemToId[info.system.system])
			systemToId[info.system.system] = nil
		end
	)

	scheduler:_addHook(
		scheduler.Hooks.SystemReplace,
		function(info: SystemsReplace)
			local newSystem = info.new.system
			local oldSystem = info.old.system

			local id = systemToId[oldSystem]
			local displaced = systemToId[newSystem]
			if displaced and displaced ~= id then
				forget(displaced)
			end
			systemToId[oldSystem] = nil
			systemToId[newSystem] = id

			jabbyScheduler:set_system_data(id, {
				name = info.new.name,
				phase = tostring(info.new.phase),
			})
		end
	)

	if scheduler._editObservers then
		table.insert(scheduler._editObservers, function(system: SystemInfo)
			local id = systemToId[system.system]
			jabbyScheduler:set_system_data(id, {
				phase = tostring(system.phase),
			})

			if finished[id] and not startupPhases[system.phase] then
				finished[id] = nil
				jabbyScheduler:set_system_data(id, { paused = false })
			end
		end)
	end

	local systemData = jabbyScheduler.system_data

	scheduler:_addHook(scheduler.Hooks.SystemCall, function(args: HookArgs)
		local system = args.system
		local id = systemToId[system.system]
		local nextFn = args.nextFn
		local phase = system.phase

		local last = runs[id]
		if last and last.nextFn == nextFn and last.phase == phase then
			return last.run
		end

		local run
		if not startupPhases[phase] then
			-- Regular systems never need startup pause bookkeeping.
			function run()
				if systemData[id] then
					jabbyScheduler:run(id, nextFn)
				else
					nextFn() -- the system was removed while another hook waited
				end
			end
		else
			function run()
				if not systemData[id] then
					-- the system was removed while another hook waited
					nextFn()
					return
				end

				if finished[id] then
					finished[id] = nil
					jabbyScheduler:set_system_data(id, { paused = false })
				end

				jabbyScheduler:run(id, nextFn)

				local data = systemData[id]
				if data and not data.paused then
					finished[id] = true
					jabbyScheduler:set_system_data(id, { paused = true })
				end
			end
		end

		runs[id] = { nextFn = nextFn, phase = phase, run = run }
		return run
	end)

	Jabby.register({
		applet = Jabby.applets.scheduler,
		name = name,
		configuration = {
			scheduler = jabbyScheduler,
		},
	})
end

function Plugin.new()
	return setmetatable({}, Plugin)
end

type SchedulerLike<U...> = {
	addPlugin: (
		self: SchedulerLike<U...>,
		plugin: Plugin<U...>
	) -> SchedulerLike<U...>,
	new: (U...) -> SchedulerLike<U...>,
	[any]: any,
}

type Plugin<U...> = {
	build: (self: Plugin<U...>, scheduler: SchedulerLike<U...>) -> (),
	cleanup: ((self: Plugin<U...>) -> ())?,
	new: () -> Plugin<U...>,
}

return (Plugin :: any) :: Plugin<...any>
