--!strict
--!optimize 2

type MatrixData = {
	matrix: { { number } },
	length: number,
	width: number,
}

local AdjacencyMatrix = {}
AdjacencyMatrix.__index = AdjacencyMatrix

function AdjacencyMatrix.__tostring(self: AdjacencyMatrix)
	local s = "\n"

	for i = 1, self.length do
		if i == 1 then
			s ..= "\n"
		end

		local sub = ""
		for j = 1, self.width do
			if j == self.width then
				sub ..= `{self.matrix[i][j]}`
				continue
			end

			sub ..= `{self.matrix[i][j]}, `
		end

		sub ..= "\n"
		s ..= sub
	end

	return s
end

function AdjacencyMatrix.extend(self: MatrixData)
	self.length = self.length + 1
	self.width = self.length + 1

	local matrix, width = self.matrix, self.width
	matrix[self.length] = table.create(width, 0)
	for i = 1, self.length - 1 do
		matrix[i][width] = 0
	end
end

function AdjacencyMatrix.setEdge(
	self: AdjacencyMatrix,
	i: number,
	j: number,
	val: number
)
	self.matrix[i][j] = val
end

-- Keep the matrix fields explicit for native code generation in the dense scan.
@native
function AdjacencyMatrix.toAdjacencyList(self: MatrixData): { { number } }
	local list = table.create(self.length) :: { { number } }

	for i = 1, self.length do
		local row = self.matrix[i]
		local neighbors: { number } = {}
		for j = 1, self.width do
			if row[j] ~= 0 then
				table.insert(neighbors, j)
			end
		end
		list[i] = neighbors
	end

	return list
end

function AdjacencyMatrix.topologicalSort(self: AdjacencyMatrix): { number }?
	local adjacencyList = self:toAdjacencyList()

	-- Reuse the output as a FIFO so wide graphs never shift queued nodes.
	local result = table.create(self.length) :: { number }
	local inDegrees = table.create(self.length, 0)

	for i = 1, self.length do
		for _, j in adjacencyList[i] do
			inDegrees[j] += 1
		end
	end

	for i = 1, self.length do
		if inDegrees[i] == 0 then
			table.insert(result, i)
		end
	end

	local head = 1
	while head <= #result do
		local i = result[head]
		head += 1

		for _, j in adjacencyList[i] do
			inDegrees[j] -= 1
			if inDegrees[j] == 0 then
				table.insert(result, j)
			end
		end
	end

	if #result ~= self.length then
		return nil
	end

	return result
end

function AdjacencyMatrix.new(): AdjacencyMatrix
	return setmetatable({
		matrix = {},
		length = 0,
		width = 0,
	}, AdjacencyMatrix)
end

export type AdjacencyMatrix = setmetatable<MatrixData, typeof(AdjacencyMatrix)>

local DependencyGraph = {}
DependencyGraph.__index = DependencyGraph

function DependencyGraph.getOrderedList<T>(self: DependencyGraph<T>): { T }?
	if self.orderedList then
		return self.orderedList
	end

	local topologicalSort = self.matrix:topologicalSort()
	if not topologicalSort then
		return nil
	end

	local orderedList = table.create(#topologicalSort) :: { T }
	for position, i in topologicalSort do
		orderedList[position] = self.nodes[i]
	end

	self.orderedList = orderedList
	return orderedList
end

--- The index of a node that gets a new edge, it is added if it's new.
function DependencyGraph._getIndex<T>(self: DependencyGraph<T>, node: T): number
	self.orderedList = nil

	local i = table.find(self.nodes, node)
	if i then
		return i
	end

	table.insert(self.nodes, node)
	self.matrix:extend()
	return #self.nodes
end

function DependencyGraph.insertBefore<T>(
	self: DependencyGraph<T>,
	node: T,
	beforeNode: T
): DependencyGraph<T>
	local i = table.find(self.nodes, beforeNode)
	if not i then
		error("Node not found in DependencyGraph:insertBefore(_, unknown)")
	end

	local j = self:_getIndex(node)

	self.matrix:setEdge(j, i, 1)

	return self
end

function DependencyGraph.insertAfter<T>(
	self: DependencyGraph<T>,
	node: T,
	afterNode: T
): DependencyGraph<T>
	local i = table.find(self.nodes, afterNode)
	if not i then
		error("Node not found in DependencyGraph:insertAfter(_, unknown)")
	end

	local j = self:_getIndex(node)

	self.matrix:setEdge(i, j, 1)

	return self
end

function DependencyGraph.insert<T>(
	self: DependencyGraph<T>,
	node: T
): DependencyGraph<T>
	local i = #self.nodes
	table.insert(self.nodes, node)
	local j = #self.nodes

	self.matrix:extend()
	self.orderedList = nil

	if i ~= 0 then
		self.matrix:setEdge(i, j, 1)
	end

	return self
end

function DependencyGraph.clone<T>(self: DependencyGraph<T>): DependencyGraph<T>
	local copy: DependencyGraph<T> = DependencyGraph.new()
	copy.nodes = table.clone(self.nodes)
	for i, row in self.matrix.matrix do
		copy.matrix.matrix[i] = table.clone(row)
	end
	copy.matrix.length = self.matrix.length
	copy.matrix.width = self.matrix.width

	return copy
end

function DependencyGraph.new<T>(): DependencyGraph<T>
	return setmetatable({
		nodes = {},
		matrix = AdjacencyMatrix.new(),
		length = 0,
		width = 0,
	}, DependencyGraph)
end

export type DependencyGraph<T> = setmetatable<{
	nodes: { T },
	orderedList: { T }?,
	matrix: AdjacencyMatrix,
	length: number,
	width: number,
}, typeof(DependencyGraph)>

return DependencyGraph
