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
				jabbyScheduler:remove_system(added)
				runs[added] = nil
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
			local id = systemToId[info.system.system]
			jabbyScheduler:remove_system(id)
			systemToId[info.system.system] = nil
			runs[id] = nil
		end
	)

	scheduler:_addHook(
		scheduler.Hooks.SystemReplace,
		function(info: SystemsReplace)
			local newSystem = info.new.system
			local oldSystem = info.old.system

			local id = systemToId[oldSystem]
			systemToId[oldSystem] = nil
			systemToId[newSystem] = id

			jabbyScheduler:set_system_data(id, {
				name = info.new.name,
				phase = tostring(info.new.phase),
			})
		end
	)

	local STARTUP_PHASES =
		{ PreStartup = true, Startup = true, PostStartup = true }
	-- startup systems that ran, but are not shown as paused yet
	local startupSystems = {}

	local function pauseStartupSystems()
		for startupId in startupSystems do
			startupSystems[startupId] = nil

			if jabbyScheduler.valid_system_ids[startupId] then
				jabbyScheduler:set_system_data(startupId, {
					paused = true,
				})
			end
		end
	end

	scheduler:_addHook(scheduler.Hooks.SystemCall, function(args: HookArgs)
		local id = systemToId[args.system.system]
		local nextFn = args.nextFn
		local phase = args.system.phase

		local last = runs[id]
		if last and last.nextFn == nextFn and last.phase == phase then
			return last.run
		end

		local isStartup = STARTUP_PHASES[tostring(phase)]

		local function run()
			if next(startupSystems) then
				pauseStartupSystems()
			end

			jabbyScheduler:run(id, nextFn)

			if isStartup then
				startupSystems[id] = true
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
