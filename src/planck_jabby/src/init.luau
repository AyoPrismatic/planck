--!strict
--!optimize 2

local Jabby = require(script.Parent.Jabby)

type SystemFn = (...never) -> ...unknown
type Run = () -> ()
type Phase = { read _name: string }

type SystemInfo = {
	name: string,
	phase: Phase,
	system: SystemFn,
}

type HookArgs = {
	system: SystemInfo,
	nextFn: Run,
}

type SystemsAddRemove = {
	system: SystemInfo,
}

type SystemsReplace = {
	new: SystemInfo,
	old: SystemInfo,
}

type Hook =
	((SystemsAddRemove) -> ())
	| ((SystemsReplace) -> ())
	| ((HookArgs) -> Run)

-- The caller supplies Planck, so the plugin has no direct Planck dependency.
type SchedulerLike<S, P, U...> = {
	read addPlugin: (S, P) -> S,
	read new: (U...) -> S,
}

type SchedulerHooks = {
	Hooks: { [string]: string },
	_addHook: (SchedulerHooks, string, Hook) -> (),
	_systemInfo: { [SystemFn]: SystemInfo },
	_runsOnce: { [Phase]: boolean }?,
	_editObservers: { (SystemInfo) -> () }?,
}

local Plugin = {}
Plugin.__index = Plugin

local n = 0

function Plugin.build<S, P, U...>(_: unknown, target: SchedulerLike<S, P, U...>)
	-- Planck keeps the hook and observer interfaces private.
	local scheduler = target :: SchedulerLike<S, P, U...> & SchedulerHooks
	n += 1

	local identifier = n > 1 and ` #{n}` or ""
	local name = `Planck{identifier}`

	local jabbyScheduler = Jabby.scheduler.create()

	local systemToId: { [SystemFn]: number } = {}
	-- what the SystemCall hook returned for a system, and for what
	local runs: { [number]: { nextFn: Run, phase: Phase, run: Run } } = {}
	-- startup systems that this plugin shows as paused because they ran
	local finished: { [number]: true } = {}
	-- the pipeline and phases that the scheduler runs once
	local startupPhases = scheduler._runsOnce or {}

	local function forget(id: number)
		jabbyScheduler:remove_system(id)
		runs[id] = nil
		finished[id] = nil
	end

	local function register(systemFn: SystemFn, systemInfo: SystemInfo)
		systemToId[systemFn] = jabbyScheduler:register_system({
			name = systemInfo.name,
			phase = tostring(systemInfo.phase),
		})
	end

	for systemFn, systemInfo in scheduler._systemInfo do
		register(systemFn, systemInfo)
	end

	scheduler:_addHook(
		scheduler.Hooks.SystemAdd,
		function(info: SystemsAddRemove)
			local added = systemToId[info.system.system]
			if added then
				forget(added)
			end

			register(info.system.system, info.system)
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
			local resume = finished[id] and not startupPhases[system.phase]
			if resume then
				finished[id] = nil
			end
			jabbyScheduler:set_system_data(id, {
				phase = tostring(system.phase),
				paused = if resume then false else nil,
			})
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
		elseif not id then
			-- An earlier hook removed the system before we got the call.
			return nextFn
		end

		local run: Run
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
				-- The system can move to a regular phase during its own call.
				if data and not data.paused and startupPhases[system.phase] then
					finished[id] = true
					jabbyScheduler:set_system_data(id, { paused = true })
				end
			end
		end

		-- A hook can supply a fresh callback every frame. Reuse only the
		-- cache entry so a delayed wrapper still calls its original nextFn.
		if last then
			last.nextFn, last.phase, last.run = nextFn, phase, run
		else
			runs[id] = { nextFn = nextFn, phase = phase, run = run }
		end
		return run
	end)

	-- Jabby 1.0.0's applet declares a single frame per id, but its factory
	-- and implementation both use a list. Match the actual factory here.
	type SchedulerApplet = {
		add_to_public: (string, { scheduler: typeof(jabbyScheduler) }) -> (),
	}
	Jabby.register({
		applet = Jabby.applets.scheduler :: SchedulerApplet,
		name = name,
		configuration = {
			scheduler = jabbyScheduler,
		},
	})
end

function Plugin.new(): Plugin
	return setmetatable({}, Plugin)
end

type Plugin = setmetatable<{
	cleanup: ((self: Plugin) -> ())?,
}, typeof(Plugin)>

return Plugin
