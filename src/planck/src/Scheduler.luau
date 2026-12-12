--!nonstrict
local DependencyGraph = require(script.Parent.DependencyGraph)
local Pipeline = require(script.Parent.Pipeline)
local Phase = require(script.Parent.Phase)

local utils = require(script.Parent.utils)
local hooks = require(script.Parent.hooks)
local conditions = require(script.Parent.conditions)

local getSystem = utils.getSystem
local getSystemName = utils.getSystemName

local isPhase = utils.isPhase
local isPipeline = utils.isPipeline

local isValidEvent = utils.isValidEvent
local getEventIdentifier = utils.getEventIdentifier
local getEventSource = utils.getEventSource

-- Recent errors in Planks itself
local recentLogs = {}
local timeLastLogged = os.clock()

--- Tells if an error wasn't reported in the last 10 seconds
local function isNewError(err): boolean
	local now = os.clock()
	if now - timeLastLogged > 10 then
		timeLastLogged = now
		recentLogs = {}
	end

	if recentLogs[err] then
		return false
	end
	recentLogs[err] = true
	return true
end

--- @type SystemFn ((U...) -> any)
--- @within Scheduler

--- @interface SystemTable
--- @within Scheduler
--- .system SystemFn<U...>
--- .phase Phase?
--- .[any] any

--- @type System SystemFn<U...> | SystemTable<U...>
--- @within Scheduler

--- @class Scheduler
---
--- An Object which handles scheduling Systems to run within different
--- Phases. The order of which Systems run will be defined either
--- implicitly by when it was added, or explicitly by tagging the system
--- with a Phase.
local Scheduler = {}
Scheduler.__index = Scheduler

Scheduler.Hooks = hooks.Hooks

--- @method addPlugin
--- @within Scheduler
--- @param plugin PlanckPlugin
---
--- Initializes a plugin with the scheduler, see the [Plugin Docs](/docs/plugins) for more information.
function Scheduler:addPlugin(plugin)
	plugin:build(self)
	table.insert(self._plugins, plugin)
	return self
end

function Scheduler:_addHook(hook, fn)
	assert(self._hooks[hook], `Unknown Hook: {hook}`)
	table.insert(self._hooks[hook], fn)

	if
		hook == hooks.Hooks.SystemCall
		or hook == hooks.Hooks.InnerSystemCall
		or hook == hooks.Hooks.OuterSystemCall
	then
		self._hasCallHooks = true
	end
end

--- @method getDeltaTime
--- @within Scheduler
--- @return number
---
--- Returns the time since the system was ran last.
--- This must be used within a registered system.
function Scheduler:getDeltaTime()
	local systemFn = debug.info(2, "f")
	local systemInfo = systemFn and self._systemInfo[systemFn]
	if systemInfo then
		return systemInfo.deltaTime or 0
	end

	-- it removed or replaced itself
	local deltaTime = systemFn and self._lastDeltaTimes[systemFn]
	if not deltaTime then
		error(
			"Scheduler:getDeltaTime() must be used within a registered system"
		)
	end

	return deltaTime
end

-- Inspiration from https://github.com/matter-ecs/matter <3
function Scheduler:_handleLogs(systemInfo, now)
	if not systemInfo.timeLastLogged then
		systemInfo.timeLastLogged = now
		systemInfo.recentLogs = {}
	elseif now - systemInfo.timeLastLogged > 10 then
		systemInfo.timeLastLogged = now
		systemInfo.recentLogs = {}
	end

	local name = debug.info(systemInfo.system, "n")

	for _, logMessage in systemInfo.logs do
		if not systemInfo.recentLogs[logMessage] then
			task.spawn(error, logMessage, 0)
			warn(
				`Planck: Error occurred in system{string.len(name) > 0 and ` '{name}'` or ""}, this error will be ignored for 10 seconds`
			)
			systemInfo.recentLogs[logMessage] = true
		end
	end

	table.clear(systemInfo.logs)
end

local function traceback(e)
	return debug.traceback(if type(e) == "string" then e else tostring(e))
end

--- What a runner yields when its system is done, a system that yields can't have it
local DONE = {}

--- A thread that runs systems, to notice when one yields
local function createRunner(scheduler)
	local runner = coroutine.create(function()
		local success, err
		while true do
			local system = coroutine.yield(DONE, success, err)
			local args = scheduler._vargs
			success, err =
				xpcall(system, traceback, table.unpack(args, 1, args.n))
			if success then
				err = nil -- what the system returned
			end
		end
	end)

	coroutine.resume(runner)

	return runner
end

--- What resuming a dead thread returns, in the words of this VM
local DEAD_MESSAGE = (function()
	local dead = coroutine.create(function() end)
	coroutine.resume(dead)
	return select(2, coroutine.resume(dead))
end)()

local function callSystem(scheduler, systemInfo)
	local runner = scheduler._idleRunner or createRunner(scheduler)
	-- a system which runs the scheduler needs another one
	scheduler._idleRunner = nil

	local resumed, done, success, err =
		coroutine.resume(runner, systemInfo.system)

	-- a system can keep the thread and close it later; checked here, not before each call
	if
		not resumed
		and done == DEAD_MESSAGE
		and coroutine.status(runner) == "dead"
	then
		runner = createRunner(scheduler)
		resumed, done, success, err =
			coroutine.resume(runner, systemInfo.system)
	end

	if done == DONE then
		scheduler._idleRunner = runner
		if success then
			return
		end
	elseif not resumed then
		err = debug.traceback(runner, tostring(done))
	else
		local source, line = debug.info(runner, 1, "sl")
		err = debug.traceback(runner, `{source}:{line}: System yielded`, 2)
		coroutine.close(runner)
	end

	table.insert(systemInfo.logs, err)
	hooks.systemError(scheduler, systemInfo, err)
end

--- The functions which call a system, through the hooks around it
local function createCalls(scheduler, systemInfo)
	local calls = {}

	function calls.system()
		callSystem(scheduler, systemInfo)
	end

	function calls.hooked()
		hooks.systemCall(scheduler, "SystemCall", systemInfo, calls.system)
	end

	function calls.inner()
		hooks.systemCall(scheduler, "InnerSystemCall", systemInfo, calls.hooked)
	end

	function calls.outer()
		hooks.systemCall(scheduler, "OuterSystemCall", systemInfo, calls.inner)
	end

	return calls
end

function Scheduler:runSystem(system)
	local systemInfo = self._systemInfo[system]

	if
		self._runIfConditions[system]
		and (
			self:_canRun(system) == false
			or self._systemInfo[system] ~= systemInfo -- a condition removed it
		)
	then
		return
	end

	local now = os.clock()

	systemInfo.deltaTime = now - (systemInfo.lastTime or now)
	systemInfo.lastTime = now

	if self._hasCallHooks then
		-- on the info itself: a weak table can't free values that lead to their key
		local calls = systemInfo._calls
		if not calls then
			calls = createCalls(self, systemInfo)
			systemInfo._calls = calls
		end

		local schedulerHooks = self._hooks
		local success, err: string? = pcall(
			if #schedulerHooks.OuterSystemCall == 0
					and #schedulerHooks.InnerSystemCall == 0
				then calls.hooked
				else calls.outer
		)
		if not success and isNewError(err) then
			task.spawn(error, err, 0)
			warn(
				`Planck: Error occurred while running hooks, this error will be ignored for 10 seconds`
			)
			hooks.systemError(
				self,
				systemInfo,
				`Error occurred while running hooks: {err}`
			)
		end
	else
		callSystem(self, systemInfo)
	end

	if #systemInfo.logs > 0 then
		self:_handleLogs(systemInfo, now)
	end
end

function Scheduler:runPhase(phase)
	if self:_canRun(phase) == false then
		return
	end

	hooks.phaseBegan(self, phase)

	local phaseToSystems = self._phaseToSystems
	local systems = phaseToSystems[phase]
	if not systems then
		systems = {}
		phaseToSystems[phase] = systems
	end

	local systemInfo = self._systemInfo

	-- A removal replaces the list of the phase
	for _, system in systems do
		local current = phaseToSystems[phase]
		if
			systemInfo[system]
			and (current == systems or table.find(current, system))
		then
			self:runSystem(system)
		end
	end

	-- and what was added after it is only in the new list
	local last, visited = systems, nil
	while phaseToSystems[phase] ~= last do
		if not visited then
			visited = {}
			for _, system in systems do
				visited[system] = true
			end
		end

		last = phaseToSystems[phase]
		for _, system in last do
			if
				not visited[system]
				and systemInfo[system]
				and (
					phaseToSystems[phase] == last
					or table.find(phaseToSystems[phase], system)
				)
			then
				visited[system] = true
				self:runSystem(system)
			end
		end
	end
end

function Scheduler:runPipeline(pipeline)
	if self:_canRun(pipeline) == false then
		return false
	end

	-- a scheduler can have its own version of a pipeline
	local dependencyGraph = self._pipelineGraphs[pipeline]
		or pipeline.dependencyGraph
	local orderedList = dependencyGraph:getOrderedList()
	assert(
		orderedList,
		`Pipeline {pipeline} contains a circular dependency, check it's Phases`
	)

	for _, phase in orderedList do
		self:runPhase(phase)
	end

	return true
end

function Scheduler:_canRun(dependent)
	local conditions = self._runIfConditions[dependent]

	if conditions then
		local args = self._vargs
		for _, runIf in conditions do
			if runIf(table.unpack(args, 1, args.n)) == false then
				return false
			end
		end
	end

	return true
end

--- @method run
--- @within Scheduler
--- @param phase Phase
--- @return Scheduler
---
--- Runs all Systems tagged with the Phase in order.

--- @method run
--- @within Scheduler
--- @param pipeline Pipeline
--- @return Scheduler
---
--- Runs all Systems tagged with any Phase within the Pipeline in order.

--- @method run
--- @within Scheduler
--- @param system System
--- @return Scheduler
---
--- Runs the System, passing in the arguments of the Scheduler, `U...`.

function Scheduler:run(dependent)
	if not dependent then
		error("No dependent specified in Scheduler:run(_)")
	end

	-- its run condition allows it once
	if not self._started then
		self._started = self:runPipeline(Pipeline.Startup)
	end

	local systemFn = getSystem(dependent)
	if systemFn then
		self:runSystem(systemFn)
	elseif isPhase(dependent) then
		self:runPhase(dependent)
	elseif isPipeline(dependent) then
		self:runPipeline(dependent)
	else
		error("Unknown dependent passed into Scheduler:run(unknown)")
	end

	return self
end

--- @method runAll
--- @within Scheduler
--- @return Scheduler
---
--- Runs all Systems within order.
---
--- :::note
--- When you add a Pipeline or Phase with an event, it will be grouped
--- with other Pipelines/Phases on that event. Otherwise, it will be
--- added to the default group.
---
--- When not running systems on Events, such as with the `runAll` method,
--- the Default group will be ran first, and then each Event Group in the
--- order created.
---
--- Pipelines/Phases in these groups are still ordered by their dependencies
--- and by the order of insertion.
--- :::
function Scheduler:runAll()
	local orderedDefaults = self._defaultDependencyGraph:getOrderedList()
	assert(
		orderedDefaults,
		"Default Group contains a circular dependency, check your Pipelines/Phases"
	)

	-- the phases of a pipeline run with it
	if not self._defaultPipeline then
		for _, dependency in orderedDefaults do
			self:run(dependency)
		end
	end

	for _, group in self._eventGroups do
		local orderedList = group.dependencyGraph:getOrderedList()
		assert(
			orderedList,
			`Event Group '{group.identifier}' contains a circular dependency, check your Pipelines/Phases`
		)
		for _, dependency in orderedList do
			self:run(dependency)
		end
	end

	return self
end

--- @method insert
--- @within Scheduler
--- @param phase Phase
--- @return Scheduler
---
--- Initializes the Phase within the Scheduler, ordering it implicitly by
--- setting it as a dependent of the previous Phase/Pipeline.

--- @method insert
--- @within Scheduler
--- @param pipeline Pipeline
--- @return Scheduler
---
--- Initializes the Pipeline and it's Phases within the Scheduler,
--- ordering the Pipeline implicitly by setting it as a dependent
--- of the previous Phase/Pipeline.

--- @method insert
--- @within Scheduler
--- @param phase Phase
--- @param instance Instance | EventLike
--- @param event string | EventLike
--- @return Scheduler
---
--- Initializes the Phase within the Scheduler, ordering it implicitly
--- by setting it as a dependent of the previous Phase/Pipeline, and
--- scheduling it to be ran on the specified event.
---
--- ```lua
--- local myScheduler = Scheduler.new()
---     :insert(myPhase, RunService, "Heartbeat")
--- ```

--- @method insert
--- @within Scheduler
--- @param pipeline Pipeline
--- @param instance Instance | EventLike
--- @param event string | EventLike
--- @return Scheduler
---
--- Initializes the Pipeline and it's Phases within the Scheduler,
--- ordering the Pipeline implicitly by setting it as a dependent of
--- the previous Phase/Pipeline, and scheduling it to be ran on the
--- specified event.
---
--- ```lua
--- local myScheduler = Scheduler.new()
---     :insert(myPipeline, RunService, "Heartbeat")
--- ```

function Scheduler:insert(dependency, instance, event)
	assert(
		isPhase(dependency) or isPipeline(dependency),
		"Unknown dependency passed to Scheduler:insert(unknown, _, _)"
	)

	if not instance then
		local dependencyGraph = self._defaultDependencyGraph
		dependencyGraph:insertBefore(dependency, self._defaultPhase)
	else
		assert(
			isValidEvent(instance, event),
			"Unknown instance/event passed to Scheduler:insert(_, instance, event)"
		)

		local dependencyGraph = self:_getEventDependencyGraph(instance, event)
		dependencyGraph:insert(dependency)
	end

	if isPhase(dependency) then
		self._phaseToSystems[dependency] = self._phaseToSystems[dependency]
			or {}
		hooks.phaseAdd(self, dependency)
	end

	return self
end

--- @method insertAfter
--- @within Scheduler
--- @param phase Phase
--- @param after Phase | Pipeline
--- @return Scheduler
---
--- Initializes the Phase within the Scheduler, ordering it
--- explicitly by setting the after Phase/Pipeline as a dependent.

--- @method insertAfter
--- @within Scheduler
--- @param pipeline Pipeline
--- @param after Phase | Pipeline
--- @return Scheduler
---
--- Initializes the Pipeline and it's Phases within the Scheduler,
--- ordering the Pipeline explicitly by setting the after Phase/Pipeline
--- as a dependent.

function Scheduler:insertAfter(dependent, after)
	assert(
		isPhase(after) or isPipeline(after),
		"Unknown dependency passed in Scheduler:insertAfter(_, unknown)"
	)
	assert(
		isPhase(dependent) or isPipeline(dependent),
		"Unknown dependent passed in Scheduler:insertAfter(unknown, _)"
	)

	local dependencyGraph = self:_getGraphOfDependency(after)
	dependencyGraph:insertAfter(dependent, after)

	if isPhase(dependent) then
		self._phaseToSystems[dependent] = self._phaseToSystems[dependent] or {}
		hooks.phaseAdd(self, dependent)
	end

	return self
end

--- @method insertBefore
--- @within Scheduler
--- @param phase Phase
--- @param before Phase | Pipeline
--- @return Scheduler
---
--- Initializes the Phase within the Scheduler, ordering it
--- explicitly by setting the before Phase/Pipeline as a dependency.

--- @method insertBefore
--- @within Scheduler
--- @param pipeline Pipeline
--- @param before Phase | Pipeline
--- @return Scheduler
---
--- Initializes the Pipeline and it's Phases within the Scheduler,
--- ordering the Pipeline explicitly by setting the before Phase/Pipeline
--- as a dependency.

function Scheduler:insertBefore(dependent, before)
	assert(
		isPhase(before) or isPipeline(before),
		"Unknown dependency passed in Scheduler:insertBefore(_, unknown)"
	)
	assert(
		isPhase(dependent) or isPipeline(dependent),
		"Unknown dependent passed in Scheduler:insertBefore(unknown, _)"
	)

	local dependencyGraph = self:_getGraphOfDependency(before)
	dependencyGraph:insertBefore(dependent, before)

	if isPhase(dependent) then
		self._phaseToSystems[dependent] = self._phaseToSystems[dependent] or {}
		hooks.phaseAdd(self, dependent)
	end

	return self
end

--- @method addSystems
--- @within Scheduler
--- @param systems System
--- @param phase Phase?
---
--- Adds the System to the Scheduler, scheduling it to be ran
--- implicitly within the provided Phase or on the default Main phase.
function Scheduler:addSystem(system, phase)
	local systemFn = getSystem(system)

	if not systemFn then
		error("Unknown system passed to Scheduler:addSystem(unknown, phase?)")
	end

	local name = getSystemName(systemFn)
	if type(system) == "table" and system.name then
		name = system.name
	end

	local systemInfo = {
		system = systemFn,
		phase = phase,
		name = name,
		logs = {},
		-- the function is in the schedule more than once
		repeated = self._systemInfo[systemFn] ~= nil,
	}

	if not phase then
		if type(system) == "table" and system.phase then
			systemInfo.phase = system.phase
		else
			systemInfo.phase = self._defaultPhase
		end
	end

	self._systemInfo[systemFn] = systemInfo

	if not self._phaseToSystems[systemInfo.phase] then
		self._phaseToSystems[systemInfo.phase] = {}
	end

	table.insert(self._phaseToSystems[systemInfo.phase], systemFn)

	hooks.systemAdd(self, systemInfo)

	if type(system) == "table" and system.runConditions then
		for _, condition in system.runConditions do
			self:addRunCondition(systemFn, condition)
		end
	end

	return self
end

--- @method addSystems
--- @within Scheduler
--- @param systems { System }
--- @param phase Phase?
---
--- Adds the Systems to the Scheduler, scheduling them to be ran
--- implicitly within the provided Phase or on the default Main phase.
function Scheduler:addSystems(systems, phase)
	if type(systems) ~= "table" then
		error("Unknown systems passed to Scheduler:addSystems(unknown, phase?)")
	end

	local foundSystem = false
	local n = 0

	for _, system in systems do
		n += 1
		if getSystem(system) then
			foundSystem = true
			self:addSystem(system, phase)
		end
	end

	if n == 0 then
		error("Empty table passed to Scheduler:addSystems({ }, phase?)")
	end

	if not foundSystem then
		error(
			"Unknown table passed to Scheduler:addSystems({ unknown }, phase?)"
		)
	end

	return self
end

--- @method editSystem
--- @within Scheduler
--- @param system System
--- @param newPhase Phase
---
--- Changes the Phase that this system is scheduled on.
function Scheduler:editSystem(system, newPhase)
	local systemFn = getSystem(system)
	local systemInfo = self._systemInfo[systemFn]
	assert(
		systemInfo,
		"Attempt to remove a non-exist system in Scheduler:removeSystem(_)"
	)

	assert(
		isPhase(newPhase),
		"Unknown phase passed to Scheduler:editSystem(_, unknown)"
	)

	-- a copy, the phase can be running
	local systems = table.clone(self._phaseToSystems[systemInfo.phase])

	local index = table.find(systems, systemFn)
	assert(index, "Unable to find system within phase")

	table.remove(systems, index)
	self._phaseToSystems[systemInfo.phase] = systems

	if not self._phaseToSystems[newPhase] then
		self._phaseToSystems[newPhase] = {}
	end
	table.insert(self._phaseToSystems[newPhase], systemFn)

	systemInfo.phase = newPhase

	for _, observer in self._editObservers do
		observer(systemInfo)
	end

	return self
end

--- @method removeSystem
--- @within Scheduler
--- @param system System
---
--- Removes the System from the Scheduler.
function Scheduler:removeSystem(system)
	local systemFn = getSystem(system)
	local systemInfo = self._systemInfo[systemFn]
	assert(
		systemInfo,
		"Attempt to remove a non-exist system in Scheduler:removeSystem(_)"
	)

	-- copies, the phases can be running
	for _, phase in
		if systemInfo.repeated
			then utils.getKeys(self._phaseToSystems)
			else { systemInfo.phase }
	do
		local systems = table.clone(self._phaseToSystems[phase])
		local index = table.find(systems, systemFn)
		while index do
			table.remove(systems, index)
			self._phaseToSystems[phase] = systems
			index = table.find(systems, systemFn, index)
		end
	end
	self._systemInfo[systemFn] = nil
	self._lastDeltaTimes[systemFn] = systemInfo.deltaTime

	local runConditions = self._runIfConditions[systemFn]
	if runConditions then
		self._runIfConditions[systemFn] = nil

		for _, condition in runConditions do
			conditions.releaseCondition(condition)
		end
	end

	hooks.systemRemove(self, systemInfo)

	return self
end

--- @method replaceSystem
--- @within Scheduler
--- @param old System
--- @param new System
---
--- Replaces the System with a new System.
function Scheduler:replaceSystem(old, new)
	local oldSystemFn = getSystem(old)
	local oldSystemInfo = self._systemInfo[oldSystemFn]
	assert(
		oldSystemInfo,
		"Attempt to replace a non-existent system in Scheduler:replaceSystem(unknown, _)"
	)

	local newSystemFn = getSystem(new)
	assert(
		newSystemFn,
		"Attempt to pass non-system in Scheduler:replaceSystem(_, unknown)"
	)

	local systems = self._phaseToSystems[oldSystemInfo.phase]

	local index = table.find(systems, oldSystemFn)
	assert(index, "Unable to find system within phase")

	table.remove(systems, index)
	table.insert(systems, index, newSystemFn)

	local copy = table.clone(oldSystemInfo)

	if newSystemFn ~= oldSystemFn and self._systemInfo[newSystemFn] then
		oldSystemInfo.repeated = true
	end
	oldSystemInfo.system = newSystemFn
	oldSystemInfo.name = if type(new) == "table" and new.name
		then new.name
		else getSystemName(newSystemFn)

	hooks.systemReplace(self, copy, oldSystemInfo)

	self._systemInfo[oldSystemFn] = nil
	self._lastDeltaTimes[oldSystemFn] = oldSystemInfo.deltaTime
	self._systemInfo[newSystemFn] = oldSystemInfo

	local runConditions = self._runIfConditions[oldSystemFn]
	if runConditions and oldSystemFn ~= newSystemFn then
		self._runIfConditions[oldSystemFn] = nil
		for _, condition in runConditions do
			self:addRunCondition(newSystemFn, condition)
			conditions.releaseCondition(condition)
		end
	end

	return self
end

--- @method addRunCondition
--- @within Scheduler
--- @param system System
--- @param fn (U...) -> boolean
---
--- Adds a Run Condition which the Scheduler will check before
--- this System is ran.

--- @method addRunCondition
--- @within Scheduler
--- @param phase Phase
--- @param fn (U...) -> boolean
---
--- Adds a Run Condition which the Scheduler will check before
--- any Systems within this Phase are ran.

--- @method addRunCondition
--- @within Scheduler
--- @param pipeline Pipeline
--- @param fn (U...) -> boolean
---
--- Adds a Run Condition which the Scheduler will check before
--- any Systems within any Phases apart of this Pipeline are ran.\

function Scheduler:addRunCondition(dependent, fn)
	local system = getSystem(dependent)
	if system then
		dependent = system
	end

	assert(
		system or isPhase(dependent) or isPipeline(dependent),
		"Attempt to pass unknown dependent into Scheduler:addRunCondition(unknown, _)"
	)

	if not self._runIfConditions[dependent] then
		self._runIfConditions[dependent] = {}
	end

	local list = self._runIfConditions[dependent]
	if not table.find(list, fn) then
		-- runOnce() of the startup phases stays the last one, it is used up when the others allow the run
		table.insert(
			list,
			if self._runsOnce[dependent] then #list else #list + 1,
			fn
		)
		conditions.useCondition(fn)
	end

	return self
end

--- Makes a pipeline that runs on an event the default group of this scheduler.
--- What was in the old default group runs before the new default phase.
function Scheduler:_setDefaultPipeline(pipeline, phase)
	local dependencyGraph = pipeline.dependencyGraph:clone()

	local previous
	for _, dependency in self._defaultDependencyGraph:getOrderedList() or {} do
		if
			dependency == Pipeline.Startup
			or dependency == self._defaultPhase
				and #(self._phaseToSystems[dependency] or {}) == 0
		then
			continue
		end

		dependencyGraph:insertBefore(dependency, phase)
		if previous then
			dependencyGraph:insertAfter(dependency, previous)
		end
		previous = dependency
	end

	self._pipelineGraphs[pipeline] = dependencyGraph
	self._defaultDependencyGraph = dependencyGraph
	self._defaultPipeline = pipeline
	self._defaultPhase = phase
end

function Scheduler:_addBuiltins()
	self._defaultPhase = Phase.new("Default")
	self._defaultDependencyGraph = DependencyGraph.new()

	self._defaultDependencyGraph:insert(Pipeline.Startup)
	self._defaultDependencyGraph:insert(self._defaultPhase)

	self:addRunCondition(Pipeline.Startup, conditions.runOnce())
	self._runsOnce[Pipeline.Startup] = true
	for _, phase in Pipeline.Startup.dependencyGraph.nodes do
		self:addRunCondition(phase, conditions.runOnce())
		self._runsOnce[phase] = true
	end
end

function Scheduler:_scheduleEvent(instance, event)
	local identifier = getEventIdentifier(instance, event)
	local connect = utils.getConnectFunction(instance, event)
	assert(
		connect,
		"Couldn't connect to event as no valid connect methods were found! Ensure the passed event has a 'Connect' or an 'on' method!"
	)

	local dependencyGraph = DependencyGraph.new()

	local callback = function()
		local orderedList = dependencyGraph:getOrderedList()

		if orderedList == nil then
			local err =
				`Event Group '{identifier}' contains a circular dependency, check your Pipelines/Phases`
			if isNewError(err) then
				task.spawn(error, err, 0)
				warn(
					`Planck: Error occurred while running event, this error will be ignored for 10 seconds`
				)
			end

			return
		end

		for _, dependency in orderedList do
			self:run(dependency)
		end
	end

	local connection = connect(callback)

	-- another instance or signal can have the same name
	local n = 1
	while self._connectedEvents[identifier] do
		n += 1
		identifier = `{getEventIdentifier(instance, event)}#{n}`
	end

	local source, sourceEvent = getEventSource(instance, event)
	table.insert(self._eventGroups, {
		identifier = identifier,
		source = source,
		event = sourceEvent,
		dependencyGraph = dependencyGraph,
	})
	self._connectedEvents[identifier] = connection or true
	self._eventDependencyGraphs[identifier] = dependencyGraph

	return dependencyGraph
end

function Scheduler:_getEventDependencyGraph(instance, event)
	local source, sourceEvent = getEventSource(instance, event)

	for _, group in self._eventGroups do
		if group.source == source and group.event == sourceEvent then
			return group.dependencyGraph
		end
	end

	return self:_scheduleEvent(instance, event)
end

function Scheduler:_getGraphOfDependency(dependency)
	if table.find(self._defaultDependencyGraph.nodes, dependency) then
		return self._defaultDependencyGraph
	end

	for _, group in self._eventGroups do
		if table.find(group.dependencyGraph.nodes, dependency) then
			return group.dependencyGraph
		end
	end

	error("Dependency does not belong to a DependencyGraph")
end

--- @within Scheduler
---
--- Disconnects all events, closes all threads, and performs
--- other cleanup work.
---
--- :::danger
--- Only use this if you intend to not use the associated
--- Scheduler anymore. It will not work as intended.
---
--- You should dereference the scheduler object so that
--- it may be garbage collected.
--- :::
---
--- :::warning
--- If you're creating a "throwaway" scheduler, you should
--- not add plugins like Jabby or the Matter Debugger to it.
--- These plugins are unable to properly be cleaned up, use
--- them with caution.
--- :::
function Scheduler:cleanup()
	if self._cleaned then
		return
	end
	self._cleaned = true

	local function attempt(fn, ...)
		local success, err = pcall(fn, ...)
		if not success then
			warn("Planck: Error occurred during cleanup:", err)
		end
	end

	for _, connection in self._connectedEvents do
		attempt(utils.disconnectEvent, connection)
	end

	for _, plugin in self._plugins do
		if plugin.cleanup then
			attempt(plugin.cleanup, plugin)
		end
	end

	if self._idleRunner then
		coroutine.close(self._idleRunner)
		self._idleRunner = nil
	end

	for _, _conditions in self._runIfConditions do
		for _, condition in _conditions do
			attempt(conditions.releaseCondition, condition)
		end
	end
end

--- @function new
--- @within Scheduler
--- @param args U...
---
--- Creates a new Scheduler, the args passed will be passed to
--- any System anytime it is ran by the Scheduler.
function Scheduler.new(...)
	local self = {}

	self._hooks = {}

	self._vargs = table.pack(...)

	self._eventGroups = {}
	self._pipelineGraphs = {}
	self._eventDependencyGraphs = {}
	self._connectedEvents = {}

	self._phaseToSystems = {}
	self._systemInfo = {}
	self._lastDeltaTimes = setmetatable({}, { __mode = "k" })

	self._runIfConditions = {}
	self._runsOnce = {}
	-- functions that planck-jabby adds, called after editSystem()
	self._editObservers = {}

	self._plugins = {}

	setmetatable(self, Scheduler)

	for _, hookName in hooks.Hooks do
		if not self._hooks[hookName] then
			self._hooks[hookName] = {}
		end
	end

	self:_addBuiltins()

	return self
end

return Scheduler
