--!strict
--!optimize 2

-- Super-duper experimental Plugin Hooks API

-- Plugins register different callback signatures under each hook name.
export type Hook = (context: any) -> ...any
type HookHost = {
	read Hooks: { [string]: string },
	read _hooks: { [string]: { Hook } },
}

local function systemAdd(scheduler: HookHost, systemInfo)
	local hooks = scheduler._hooks[scheduler.Hooks.SystemAdd]
	if #hooks == 0 then
		return
	end

	local info = {
		scheduler = scheduler,
		system = systemInfo,
	}

	for _, hook in hooks do
		local success, err = pcall(hook, info)
		if not success then
			warn("Unexpected error in hook:", err)
		end
	end
end

local function systemRemove(scheduler: HookHost, systemInfo)
	local hooks = scheduler._hooks[scheduler.Hooks.SystemRemove]
	if #hooks == 0 then
		return
	end

	local info = {
		scheduler = scheduler,
		system = systemInfo,
	}

	for _, hook in hooks do
		local success, err = pcall(hook, info)
		if not success then
			warn("Unexpected error in hook:", err)
		end
	end
end

local function systemReplace(scheduler: HookHost, oldSystemInfo, newSystemInfo)
	local hooks = scheduler._hooks[scheduler.Hooks.SystemReplace]
	if #hooks == 0 then
		return
	end

	local info = {
		scheduler = scheduler,
		new = newSystemInfo,
		old = oldSystemInfo,
	}

	for _, hook in hooks do
		local success, err = pcall(hook, info)
		if not success then
			warn("Unexpected error in hook:", err)
		end
	end
end

local function systemCall(
	scheduler: HookHost,
	hookName: string,
	systemInfo,
	nextFn: () -> ()
)
	local hooks = scheduler._hooks[scheduler.Hooks[hookName]]

	if hooks then
		for _, hook in hooks do
			nextFn = hook({
				scheduler = scheduler,
				system = systemInfo,
				nextFn = nextFn,
			})

			if not nextFn then
				local source, line = debug.info(hook, "sl")
				warn(
					`{source}:{line}: Expected 'SystemCall' hook to return a function`
				)
			end
		end
	end

	nextFn()
end

local function systemError(scheduler: HookHost, systemInfo, err)
	local hooks = scheduler._hooks[scheduler.Hooks["SystemError"]]

	if hooks then
		for _, hook in hooks do
			local success, hookErr = pcall(hook, {
				scheduler = scheduler,
				system = systemInfo,
				error = err,
			})
			if not success then
				warn("Unexpected error in hook:", hookErr)
			end
		end
	end
end

local function phaseAdd(scheduler: HookHost, phase)
	local hooks = scheduler._hooks[scheduler.Hooks.PhaseAdd]
	if #hooks == 0 then
		return
	end

	local info = {
		scheduler = scheduler,
		phase = phase,
	}

	for _, hook in hooks do
		local success, err = pcall(hook, info)
		if not success then
			warn("Unexpected error in hook:", err)
		end
	end
end

local function phaseBegan(scheduler: HookHost, phase)
	local hooks = scheduler._hooks[scheduler.Hooks.PhaseBegan]
	if #hooks == 0 then
		return
	end

	local info = {
		scheduler = scheduler,
		phase = phase,
	}

	for _, hook in hooks do
		local success, err = pcall(hook, info)
		if not success then
			warn("Unexpected error in hook:", err)
		end
	end
end

local Hooks: { [string]: string } = {
	SystemAdd = "SystemAdd",
	SystemRemove = "SystemRemove",
	SystemReplace = "SystemReplace",
	SystemError = "SystemError",

	OuterSystemCall = "OuterSystemCall",
	InnerSystemCall = "InnerSystemCall",
	SystemCall = "SystemCall",

	PhaseAdd = "PhaseAdd",
	PhaseBegan = "PhaseBegan",
}

return {
	Hooks = Hooks,

	systemAdd = systemAdd,
	systemRemove = systemRemove,
	systemReplace = systemReplace,
	systemCall = systemCall,
	systemError = systemError,
	phaseAdd = phaseAdd,
	phaseBegan = phaseBegan,
}
