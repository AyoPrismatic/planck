--!strict
--!optimize 2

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

type Phase = Phase.Phase
type Pipeline = Pipeline.Pipeline
type Dependency = Phase | Pipeline
type Graph = DependencyGraph.DependencyGraph<Dependency>
type SystemFn = utils.SystemFn
type Condition = (...any) -> boolean
type ConditionInput = Condition | { unknown }
export type System = SystemFn | {
	read system: SystemFn,
	read phase: Phase?,
	read name: string?,
	read runConditions: { ConditionInput }?,
}

type SystemInfo = {
	system: SystemFn,
	phase: Phase,
	name: string,
	repeated: boolean,
	lastTime: number?,
	deltaTime: number?,
	timeLastLogged: number?,
	recentLogs: { [string]: boolean }?,
	logs: { string },
	_calls: { [string]: () -> ...any }?,
}

type EventGroup = {
	identifier: string,
	source: unknown,
	event: unknown,
	dependencyGraph: Graph,
}

type Plugin = {
	build: (self: Plugin, scheduler: Scheduler) -> (),
	cleanup: ((self: Plugin) -> ())?,
}

-- Recent errors in Planck itself
local recentLogs: { [unknown]: boolean } = {}
local timeLastLogged = os.clock()

--- Tells if an error wasn't reported in the last 10 seconds
local function isNewError(err: unknown): boolean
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
function Scheduler.addPlugin(self: Scheduler, plugin: Plugin): Scheduler
	plugin:build(self)
	table.insert(self._plugins, plugin)
	return self
end

function Scheduler._addHook(self: Scheduler, hook: string, fn: hooks.Hook): ()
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
function Scheduler.getDeltaTime(self: Scheduler): number
	local systemFn: SystemFn? = debug.info(2, "f")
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
function Scheduler._handleLogs(
	_self: Scheduler,
	systemInfo: SystemInfo,
	now: number
): ()
	local last = systemInfo.timeLastLogged
	if not last or now - last > 10 then
		systemInfo.timeLastLogged = now
		systemInfo.recentLogs = {}
	end
	local logged = systemInfo.recentLogs :: { [string]: boolean }

	local name: string = debug.info(systemInfo.system, "n")

	for _, logMessage in systemInfo.logs do
		if not logged[logMessage] then
			task.spawn(error, logMessage, 0)
			warn(
				`Planck: Error occurred in system{string.len(name) > 0 and ` '{name}'` or ""}, this error will be ignored for 10 seconds`
			)
			logged[logMessage] = true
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
local function createRunner(scheduler: Scheduler): thread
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

local function callSystem(scheduler: Scheduler, systemInfo: SystemInfo)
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

	table.insert(systemInfo.logs, err :: string)
	hooks.systemError(scheduler, systemInfo, err)
end

--- The functions which call a system, through the hooks around it
local function createCalls(scheduler: Scheduler, systemInfo: SystemInfo)
	local calls: { [string]: () -> ...any } = {}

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

function Scheduler.runSystem(self: Scheduler, system: SystemFn): ()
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

	if not systemInfo then
		error(
			"Attempted to run a non-registered system, make sure it is added to the Scheduler"
		)
	end

	local now = os.clock()

	systemInfo.deltaTime = now - (systemInfo.lastTime or now)
	systemInfo.lastTime = now

	if self._hasCallHooks then
		-- on the info itself: a weak table can't free values that lead to their key
		local cached = systemInfo._calls
		local calls = cached or createCalls(self, systemInfo)
		if not cached then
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

function Scheduler.runPhase(self: Scheduler, phase: Dependency): ()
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
	if phaseToSystems[phase] == systems then
		return
	end
	local visited: { [SystemFn]: boolean } = {}
	for _, system in systems do
		visited[system] = true
	end

	local last = systems
	while phaseToSystems[phase] ~= last do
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

function Scheduler.runPipeline(self: Scheduler, pipeline: Pipeline): boolean
	if self:_canRun(pipeline) == false then
		return false
	end

	-- a scheduler can have its own version of a pipeline
	local dependencyGraph = self._pipelineGraphs[pipeline]
	local orderedList = if dependencyGraph
		then dependencyGraph:getOrderedList()
		else pipeline.dependencyGraph:getOrderedList()
	if not orderedList then
		error(
			`Pipeline {pipeline} contains a circular dependency, check it's Phases`
		)
	end

	for _, phase in orderedList do
		self:runPhase(phase)
	end

	return true
end

function Scheduler._canRun(
	self: Scheduler,
	dependent: Dependency | SystemFn
): boolean
	local runConditions = self._runIfConditions[dependent]

	if runConditions then
		local args = self._vargs
		for _, runIf in runConditions do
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

function Scheduler.run(
	self: Scheduler,
	dependent: Dependency | System
): Scheduler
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
		self:runPhase(dependent :: Phase)
	elseif isPipeline(dependent) then
		self:runPipeline(dependent :: Pipeline)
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
function Scheduler.runAll(self: Scheduler): Scheduler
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
		if not orderedList then
			error(
				`Event Group '{group.identifier}' contains a circular dependency, check your Pipelines/Phases`
			)
		end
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

function Scheduler.insert(
	self: Scheduler,
	dependency: Dependency,
	instance: unknown?,
	event: unknown?
): Scheduler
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

function Scheduler.insertAfter(
	self: Scheduler,
	dependent: Dependency,
	after: Dependency
): Scheduler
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

function Scheduler.insertBefore(
	self: Scheduler,
	dependent: Dependency,
	before: Dependency
): Scheduler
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
function Scheduler.addSystem(
	self: Scheduler,
	system: System,
	phase: Phase?
): Scheduler
	local systemFn = getSystem(system)

	if not systemFn then
		error("Unknown system passed to Scheduler:addSystem(unknown, phase?)")
	end

	local name = getSystemName(systemFn)
	if type(system) == "table" and system.name then
		name = system.name
	end

	local systemInfo: SystemInfo = {
		system = systemFn,
		phase = phase
			or (if type(system) == "table" then system.phase else nil)
			or self._defaultPhase,
		name = name,
		logs = {},
		-- the function is in the schedule more than once
		repeated = self._systemInfo[systemFn] ~= nil,
	}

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
function Scheduler.addSystems(
	self: Scheduler,
	systems: { System },
	phase: Phase?
): Scheduler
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
function Scheduler.editSystem(
	self: Scheduler,
	system: System,
	newPhase: Phase
): Scheduler
	local systemFn = getSystem(system)
	local systemInfo = systemFn and self._systemInfo[systemFn]
	assert(
		systemFn and systemInfo,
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
function Scheduler.removeSystem(self: Scheduler, system: System): Scheduler
	local systemFn = getSystem(system)
	local systemInfo = systemFn and self._systemInfo[systemFn]
	assert(
		systemFn and systemInfo,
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
function Scheduler.replaceSystem(
	self: Scheduler,
	old: System,
	new: System
): Scheduler
	local oldSystemFn = getSystem(old)
	local oldSystemInfo = oldSystemFn and self._systemInfo[oldSystemFn]
	assert(
		oldSystemFn and oldSystemInfo,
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

	systems[index] = newSystemFn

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

-- selene: allow(unused_variable)
function Scheduler.addRunCondition(
	self: Scheduler,
	target: Dependency | System,
	input: ConditionInput,
	...: unknown
): Scheduler
	-- Roblox-TS may box onEvent's multiple results. Keep callable objects intact.
	local fn = if type(input) == "table" and getmetatable(input) == nil
		then input[1] :: Condition
		else input :: Condition

	local system = getSystem(target)
	local dependent = system or target :: Dependency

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
function Scheduler._setDefaultPipeline(
	self: Scheduler,
	pipeline: Pipeline,
	phase: Phase
): ()
	local dependencyGraph = pipeline.dependencyGraph:clone() :: Graph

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

function Scheduler._addBuiltins(self: Scheduler): ()
	self._defaultPhase = Phase.new("Default")
	self._defaultDependencyGraph = DependencyGraph.new() :: Graph

	self._defaultDependencyGraph:insert(Pipeline.Startup)
	self._defaultDependencyGraph:insert(self._defaultPhase)

	self:addRunCondition(Pipeline.Startup, conditions.runOnce())
	self._runsOnce[Pipeline.Startup] = true
	for _, phase in Pipeline.Startup.dependencyGraph.nodes do
		self:addRunCondition(phase, conditions.runOnce())
		self._runsOnce[phase] = true
	end
end

function Scheduler._scheduleEvent(
	self: Scheduler,
	instance: unknown,
	event: unknown
): Graph
	local identifier = getEventIdentifier(instance, event)
	local connect = utils.getConnectFunction(instance, event)
	assert(
		connect,
		"Couldn't connect to event as no valid connect methods were found! Ensure the passed event has a 'Connect' or an 'on' method!"
	)

	local dependencyGraph = DependencyGraph.new() :: Graph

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

function Scheduler._getEventDependencyGraph(
	self: Scheduler,
	instance: unknown,
	event: unknown
): Graph
	local source, sourceEvent = getEventSource(instance, event)

	for _, group in self._eventGroups do
		if group.source == source and group.event == sourceEvent then
			return group.dependencyGraph
		end
	end

	return self:_scheduleEvent(instance, event)
end

function Scheduler._getGraphOfDependency(
	self: Scheduler,
	dependency: Dependency
): Graph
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
function Scheduler.cleanup(self: Scheduler): ()
	if self._cleaned then
		return
	end
	self._cleaned = true

	local function attempt(fn: (...any) -> ...any, ...: any)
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
function Scheduler.new(...: any): Scheduler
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

	local scheduler = setmetatable(self, Scheduler) :: Scheduler

	for _, hookName in hooks.Hooks do
		if not scheduler._hooks[hookName] then
			scheduler._hooks[hookName] = {}
		end
	end

	scheduler:_addBuiltins()

	return scheduler
end

type Scheduler = setmetatable<{
	_hooks: { [string]: { hooks.Hook } },
	_vargs: { [number]: any, n: number },
	_eventGroups: { EventGroup },
	_pipelineGraphs: { [Pipeline]: Graph },
	_eventDependencyGraphs: { [string]: Graph },
	_connectedEvents: { [string]: utils.ConnectionLike | boolean },
	_phaseToSystems: { [Dependency]: { SystemFn } },
	_systemInfo: { [SystemFn]: SystemInfo },
	_lastDeltaTimes: { [SystemFn]: number },
	_runIfConditions: { [Dependency | SystemFn]: { Condition } },
	_runsOnce: { [Dependency | SystemFn]: boolean },
	_editObservers: { (SystemInfo) -> () },
	_plugins: { Plugin },
	_defaultPhase: Phase,
	_defaultDependencyGraph: Graph,
	_defaultPipeline: Pipeline?,
	_idleRunner: thread?,
	_started: boolean?,
	_cleaned: boolean?,
	_hasCallHooks: boolean?,
}, typeof(Scheduler)>

return Scheduler
