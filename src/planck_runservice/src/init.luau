--!strict
--!optimize 2

local RunService = game:GetService("RunService")

local Planck = require(script.Parent.Planck)

local Phase = Planck.Phase
local Pipeline = Planck.Pipeline

local Phases = {
	PreRender = Phase.new("PreRender"),
	PreAnimation = Phase.new("PreAnimation"),
	PreSimulation = Phase.new("PreSimulation"),
	PostSimulation = Phase.new("PostSimulation"),

	First = Phase.new("First"),
	PreUpdate = Phase.new("PreUpdate"),
	Update = Phase.new("Update"),
	PostUpdate = Phase.new("PostUpdate"),
	Last = Phase.new("Last"),
}
export type Phases = typeof(Phases)

local Pipelines = {
	Heartbeat = Pipeline.new("HeartbeatPipeline")
		:insert(Phases.First)
		:insert(Phases.PreUpdate)
		:insert(Phases.Update)
		:insert(Phases.PostUpdate)
		:insert(Phases.Last),
	PreRender = Pipeline.new("PreRenderPipeline"):insert(Phases.PreRender),
	PreAnimation = Pipeline.new("PreAnimationPipeline")
		:insert(Phases.PreAnimation),
	PreSimulation = Pipeline.new("PreSimulationPipeline")
		:insert(Phases.PreSimulation),
	PostSimulation = Pipeline.new("PostSimulationPipeline")
		:insert(Phases.PostSimulation),
}
export type Pipelines = typeof(Pipelines)

-- the order of a frame, for scheduler:runAll()
local EVENTS: { keyof<Pipelines> } = {
	"PreRender",
	"PreAnimation",
	"PreSimulation",
	"PostSimulation",
	"Heartbeat",
}

-- Only this overload of Scheduler:insert is needed. Avoid recursively
-- expanding the scheduler's plugin and system types for each argument pack.
type EventScheduler = {
	read insert: (
		self: any,
		pipeline: Planck.Pipeline,
		service: RunService,
		event: string
	) -> (),
}

-- The fork keeps default pipeline management private to the scheduler.
type Defaults = {
	_defaultPipeline: Planck.Pipeline?,
	_setDefaultPipeline: (Defaults, Planck.Pipeline, Planck.Phase) -> (),
}

local Plugin = {}
Plugin.__index = Plugin

function Plugin.build(_: unknown, scheduler: EventScheduler)
	local defaults = scheduler :: EventScheduler & Defaults
	if defaults._defaultPipeline == Pipelines.Heartbeat then
		return -- added twice
	end

	for _, event in EVENTS do
		scheduler:insert(Pipelines[event], RunService, event)
	end

	defaults:_setDefaultPipeline(Pipelines.Heartbeat, Phases.Update)
end

type Plugin = {
	build: typeof(Plugin.build),
	cleanup: ((self: Plugin) -> ())?,
	new: () -> Plugin,
	[string]: unknown,
}

function Plugin.new(): Plugin
	return setmetatable({}, Plugin) :: Plugin
end

return {
	Plugin = Plugin,
	Phases = Phases,
	Pipelines = Pipelines,
}
