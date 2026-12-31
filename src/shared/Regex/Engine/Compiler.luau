--!strict
--!native
--!optimize 2
-- Turns a syntax tree into a flat list of instructions for the Matcher.
local Types = require("../Shared/Types")

type Node = Types.Node
type Instruction = Types.Instruction
type Program = Types.Program

local Compiler = {}

local MAX_PROGRAM = 50000
local MAX_EMITS = 200000 -- bounds compile time, even for nodes that emit nothing

-- Longest possible length of a node in characters (bounds lookbehind scanning)
local function maxLength(node: Node): number
	if node.t == "char" or node.t == "set" then
		return 1
	elseif node.t == "assert" or node.t == "look" then
		return 0
	elseif node.t == "group" or node.t == "atomic" then
		return maxLength(node.node)
	elseif node.t == "repeat" then
		local inner = maxLength(node.node)
		return if inner == 0 or node.max == 0 then 0 else inner * node.max
	elseif node.t == "seq" then
		local total = 0
		for _, item in node.items do
			total += maxLength(item)
		end
		return total
	elseif node.t == "alt" then
		local best = 0
		for _, option in node.options do
			best = math.max(best, maxLength(option))
		end
		return best
	end
	return math.huge -- backreference
end

function Compiler.compile(tree: Node): Program
	local size, emits, registers = 0, 0, 0

	local function program(root: Node): Program
		local code: Program = {}

		local function add(op: Types.Opcode, x: number?, y: number?): Instruction
			size += 1
			if size > MAX_PROGRAM then
				error("regex: pattern is too large", 0)
			end
			local ins: Instruction = { op = op, x = x or 0, y = y or 0, flag = false, neg = false }
			table.insert(code, ins)
			return ins
		end
		local function here(): number
			return #code + 1
		end

		local function branch(split: Instruction, greedy: boolean, body: number, out: number)
			split.x = if greedy then body else out
			split.y = if greedy then out else body
		end

		local function emit(node: Node)
			emits += 1
			if emits > MAX_EMITS then
				error("regex: pattern is too large", 0)
			end

			if node.t == "char" then
				add("char", node.c)
			elseif node.t == "set" then
				add("set").f = node.f
			elseif node.t == "assert" then
				add("assert").kind = node.kind
			elseif node.t == "seq" then
				for _, item in node.items do
					emit(item)
				end
			elseif node.t == "group" then
				add("save", node.index * 2 + 1)
				emit(node.node)
				add("save", node.index * 2 + 2)
			elseif node.t == "alt" then
				local jumps: { Instruction } = {}
				for i, option in node.options do
					if i < #node.options then
						local split = add("split")
						split.x = here()
						emit(option)
						table.insert(jumps, add("jump"))
						split.y = here()
					else
						emit(option)
					end
				end
				for _, jump in jumps do
					jump.x = here()
				end
			elseif node.t == "backref" then
				add("backref", node.ref).flag = node.ci
			elseif node.t == "atomic" then
				add("atomic").sub = program(node.node)
			elseif node.t == "look" then
				local ins = add("look", if node.ahead then 0 else maxLength(node.node))
				ins.sub = program(node.node)
				ins.flag = node.ahead
				ins.neg = node.neg
			elseif node.t == "repeat" then
				local inner, min, max, greedy = node.node, node.min, node.max, node.greedy

				-- fast path: repeating a single character
				if inner.t == "set" then
					add(if greedy then "greedy" else "lazy", min, max).f = inner.f
					return
				elseif inner.t == "char" then
					local want = inner.c
					add(if greedy then "greedy" else "lazy", min, max).f = function(c: number)
						return c == want
					end
					return
				end

				for _ = 1, min do
					emit(inner)
				end

				if max == math.huge then
					registers += 1
					local register = registers
					local top = here()
					local split = add("split")
					local body = here()
					add("mark", register)
					emit(inner)
					local check = add("check", register) -- leave the loop on an empty iteration
					add("jump", top)
					check.y = here()
					branch(split, greedy, body, here())
				else
					local splits: { { split: Instruction, body: number } } = {}
					for _ = 1, max - min do
						local split = add("split")
						table.insert(splits, { split = split, body = here() })
						emit(inner)
					end
					for _, entry in splits do
						branch(entry.split, greedy, entry.body, here())
					end
				end
			end
		end

		emit(root)
		add("match")
		table.freeze(code)
		return code
	end

	return program(tree)
end

return table.freeze(Compiler)
