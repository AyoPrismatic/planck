--!strict
--!optimize 2

local utils = require(script.Parent.utils)
local getConnectFunction = utils.getConnectFunction

type GenericTable = utils.GenericTable
type SignalLike<U...> = utils.SignalLike<U...>
type ConnectionLike = utils.ConnectionLike
type ConnectFn<T, U...> = utils.ConnectFn<T, U...>
type Callback<U...> = utils.Callback<U...>

type Predicate<U...> = (U...) -> boolean
type Condition = Predicate<...any>

--- @class Conditions
---
--- Conditions can be used in systems or as Run Conditions.

--- @within Conditions
--- @param time number -- Time in seconds
--- @return hasTimePassed () -> boolean
---
--- A Throttle condition which checks whether the amount of
--- time given has passed or not.
local function timePassed(time: number): Condition
	local storedTime: number?

	return function()
		local now = os.clock()
		if storedTime == nil or now - storedTime >= time then
			storedTime = now
			return true
		end

		return false
	end
end

--- @within Conditions
--- @return hasRanOnce () -> boolean
---
--- Checks whether the condition has been called once before
local function runOnce(): Condition
	local hasRan = false

	return function()
		if not hasRan then
			hasRan = true
			return true
		end

		return false
	end
end

type CollectEvents<U...> = () -> () -> (number, U...)

local conditionToCleanupFn: { [Condition]: () -> () } = {}

-- how many systems, phases and pipelines of all schedulers use a condition
local users: { [Condition]: number } = setmetatable({}, { __mode = "k" }) :: any
-- what an isNot() condition wraps
local inverted: { [Condition]: Condition } = setmetatable({}, { __mode = "k" }) :: any

local function useCondition(condition: Condition)
	local count = users[condition] or 0
	users[condition] = count + 1

	local inner = inverted[condition]
	if inner and count == 0 then
		useCondition(inner)
	end
end

--- Cleans the condition up if this was its last user
local function releaseCondition(condition: Condition)
	local count = (users[condition] or 1) - 1
	if count > 0 then
		users[condition] = count
		return
	end
	users[condition] = nil

	local inner = inverted[condition]
	if inner then
		releaseCondition(inner)
	end

	local cleanup = conditionToCleanupFn[condition]
	if cleanup then
		conditionToCleanupFn[condition] = nil
		cleanup()
	end
end

type GetDisconnectFn = () -> () -> ()

type OnEventFn =
	-- RBXScriptSignal & nil
	(<U...>(
		RBXScriptSignal<U...>
	) -> (Condition, CollectEvents<U...>, GetDisconnectFn))
	-- Instance & RBXScriptSignal
	-- Instance & string
	& (<U...>(
		Instance,
		RBXScriptSignal<U...> | string
	) -> (Condition, CollectEvents<U...>, GetDisconnectFn))
	-- SignalLike & nil
	& (<U...>(
		SignalLike<U...>
	) -> (Condition, CollectEvents<U...>, GetDisconnectFn))
	-- table & string
	& (<U...>(
		GenericTable,
		string
	) -> (Condition, CollectEvents<U...>, GetDisconnectFn))
	-- table & connectable method
	& (<T, U...>(
		GenericTable,
		(GenericTable, Callback<U...>, ...any) -> T?
	) -> (Condition, CollectEvents<U...>, GetDisconnectFn))
	-- connectable function
	& (<T, U...>(
		(Callback<U...>, ...any) -> T?
	) -> (Condition, CollectEvents<U...>, GetDisconnectFn))

--- @within Conditions
--- @param instance RBXScriptSignal | Instance | SignalLike<...any> | GenericTable | ((Callback<U...>,...any) -> ...any)
--- @param event (RBXScriptSignal | string | (...any) -> ())?
--- @return hasNewEvent () -> boolean
--- @return collectEvents () -> () -> (number, U...)
--- @return getDisconnectFn () -> () -> ()
---
--- Checks for any new events and allows for the collection of
--- those events.\
--- \
--- Read [OnEvent](../docs/design/conditions#on-event) for more information.
local function onEvent<U...>(
	instance,
	event
): (Condition, CollectEvents<U...>, () -> () -> ())
	local connect = getConnectFunction(instance, event)
	assert(connect, "Event passed to .onEvent is not valid")

	local newEvent = false
	local queue: { { any } } = {}
	-- how many arguments, for events that end with nil
	local counts: { number } = {}
	local first, last = 1, 0

	local connection: ConnectionLike?
	local hasNewEvent: Condition

	local function disconnect()
		conditionToCleanupFn[hasNewEvent] = nil
		if not connection then
			return
		end

		utils.disconnectEvent(connection)
		connection = nil
	end

	local function callback(...: U...)
		newEvent = true
		last += 1
		local args = { ... }
		queue[last] = args
		local count = select("#", ...)
		if #args ~= count then
			counts[last] = count
		end
	end

	connection = connect(callback)

	function hasNewEvent()
		if newEvent then
			newEvent = false
			return true
		end

		if last > 0 then
			table.clear(queue)
			table.clear(counts)
			first, last = 1, 0
		end
		return false
	end

	local function collectEvents()
		local n = 0
		return function(): (number, U...)
			n += 1

			local args = queue[first]

			if args then
				queue[first] = nil
				local count = counts[first]
				counts[first] = nil
				first += 1
				if count then
					return n, table.unpack(args, 1, count)
				end
				return n, table.unpack(args)
			end

			-- empty: without this the window moves into the hash part of the table
			first, last = 1, 0
			return nil :: any
		end
	end

	local function getDisconnectFn()
		return disconnect
	end

	conditionToCleanupFn[hasNewEvent] = disconnect

	return hasNewEvent, collectEvents, getDisconnectFn
end

--- @within Conditions
--- @param condition (U...) -> boolean
--- @return inverseCondition (U...) -> boolean
---
--- Inverses a given condition.

-- selene: allow(unused_variable)
local function isNot<U...>(condition: Predicate<U...>, ...: unknown): Predicate<U...>
	local function inverse(...: U...)
		return not condition(...)
	end

	inverted[inverse] = condition :: Condition
	return inverse
end

return {
	timePassed = timePassed,
	runOnce = runOnce,
	onEvent = onEvent :: OnEventFn,
	isNot = isNot,

	useCondition = useCondition,
	releaseCondition = releaseCondition,
}
