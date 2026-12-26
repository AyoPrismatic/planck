--!strict
--!optimize 2

export type SystemFn = (...any) -> ...any

local function getSystem(system: unknown): SystemFn?
	if type(system) == "function" then
		return system :: SystemFn
	elseif type(system) == "table" and system.system then
		return system.system :: SystemFn
	end
	return nil
end

local function getSystemName(system: SystemFn): string
	local name: string = debug.info(system, "n")
	if not name or string.len(name) == 0 then
		local source, line = debug.info(system, "sl")
		name = `{source}:{line}`
	end

	return name
end

local function isPhase(phase: unknown): { read _type: "phase" }?
	if type(phase) == "table" and phase._type == "phase" then
		return phase
	else
		return nil
	end
end

local function isPipeline(pipeline: unknown): { read _type: "pipeline" }?
	if type(pipeline) == "table" and pipeline._type == "pipeline" then
		return pipeline
	else
		return nil
	end
end

local function getKeys<K>(t: { [K]: any }): { K }
	local keys = {}
	for key in t do
		table.insert(keys, key)
	end
	return keys
end

local function getEventIdentifier(instance, event)
	return `{instance}{event and `@{event}` or ""}`
end

--- What identifies an event: a signal is the same one, however it was found
local function getEventSource(instance, event): (any, any)
	local signal = event
	if typeof(instance) == "Instance" and type(event) == "string" then
		signal = (instance :: any)[event]
	end

	if typeof(signal) == "RBXScriptSignal" then
		return signal, nil
	end

	return instance, event
end

local EVENT_CONNECT_METHODS = { "Connect", "On", "on", "connect" }

export type ConnectionLike = RBXScriptConnection | {
	disconnect: (self: ConnectionLike, ...any) -> any,
	[any]: any,
} | {
	Disconnect: (self: ConnectionLike, ...any) -> any,
	[any]: any,
} | {
	destroy: (self: ConnectionLike, ...any) -> any,
	[any]: any,
} | {
	Destroy: (self: ConnectionLike, ...any) -> any,
	[any]: any,
} | (...any) -> any

local EVENT_DISCONNECT_METHODS =
	{ "disconnect", "Disconnect", "destroy", "Destroy" }

local function disconnectEvent(connection: ConnectionLike)
	if type(connection) == "function" then
		connection()
		return
	elseif typeof(connection) == "RBXScriptConnection" then
		(connection :: RBXScriptConnection):Disconnect()
		return
	elseif type(connection) == "table" then
		local object = connection :: { [string]: unknown }
		for _, method in EVENT_DISCONNECT_METHODS do
			local disconnect = object[method]
			if type(disconnect) == "function" then
				(disconnect :: (unknown) -> ())(connection)
				return
			end
		end
	end
end

export type Callback<U...> = (U...) -> ...any
export type ConnectFn<T, U...> = (callback: (U...) -> ...any) -> T
export type GenericTable = { [any]: any }

export type SignalLike<U...> =
	{
		connect: (self: SignalLike<U...>, Callback<U...>, ...any?) -> any,
		[any]: any,
	}
	| {
		Connect: (self: SignalLike<U...>, Callback<U...>, ...any?) -> any,
		[any]: any,
	}
	| {
		on: (self: SignalLike<U...>, Callback<U...>, ...any?) -> any,
		[any]: any,
	}
	| {
		On: (self: SignalLike<U...>, Callback<U...>, ...any?) -> any,
		[any]: any,
	}

type GetConnectFn<U...> =
	-- RBXScriptSignal & nil
	((RBXScriptSignal<U...>) -> ConnectFn<RBXScriptConnection, U...>)
	-- Instance & RBXScriptSignal
	-- Instance & string
	& ((
		Instance,
		RBXScriptSignal<U...> | string
	) -> ConnectFn<RBXScriptConnection, U...>)
	-- SignalLike & nil
	& ((SignalLike<U...>) -> ConnectFn<any, U...>)
	-- table & string
	& ((GenericTable, string) -> ConnectFn<any, U...>)
	-- table & connectable method
	& (<T>(
		GenericTable,
		(GenericTable, Callback<U...>, ...any) -> T
	) -> ConnectFn<T, U...>)
	-- connectable function
	& (<T>((Callback<U...>, ...any) -> T) -> ConnectFn<T, U...>)
	-- Dynamic event lookup can also fail validation.
	& ((unknown, unknown) -> ConnectFn<ConnectionLike?, ...any>?)

-- This function is inspired by useEvent in Matter, a library by evaera (https://github.com/evaera)
-- License: Copyright (c) 2021 Eryn L. K., MIT License
-- Source: https://github.com/matter-ecs/matter/blob/main/lib/hooks/useEvent.luau
local function getConnectFunction(
	instance: unknown,
	event: unknown
): ConnectFn<any, ...any>?
	local eventInstance: unknown = instance

	if typeof(event) == "RBXScriptSignal" or type(event) == "table" then
		eventInstance = event
	elseif type(event) == "string" then
		eventInstance = (instance :: any)[event]
	end

	if type(eventInstance) == "function" then
		local connect = eventInstance :: (...any) -> any
		-- a method has a parameter for its object, next to the callback
		if type(event) == "string" and debug.info(connect, "a") >= 2 then
			return function(callback: Callback<...any>): any
				return connect(instance, callback)
			end
		end

		return connect
	elseif typeof(eventInstance) == "RBXScriptSignal" then
		return function(callback: Callback<...any>): any
			return (eventInstance :: RBXScriptSignal):Connect(callback)
		end
	end

	if type(eventInstance) == "table" then
		local object = eventInstance :: GenericTable
		if type(event) == "function" then
			return function(callback: Callback<...any>): any
				return (event :: (GenericTable, Callback<...any>) -> any)(
					object,
					callback
				)
			end
		end

		for _, method in EVENT_CONNECT_METHODS do
			if type(object[method]) ~= "function" then
				continue
			end

			return function(callback: Callback<...any>): any
				return object[method](eventInstance, callback)
			end
		end
	end

	return nil
end

local function isValidEvent(instance, event)
	return getConnectFunction(instance, event) ~= nil
end

return {
	getSystem = getSystem,
	getSystemName = getSystemName,
	isPhase = isPhase,
	isPipeline = isPipeline,
	getKeys = getKeys,
	getEventIdentifier = getEventIdentifier,
	getEventSource = getEventSource,
	isValidEvent = isValidEvent,
	getConnectFunction = getConnectFunction :: GetConnectFn<...any>,
	disconnectEvent = disconnectEvent,
}
