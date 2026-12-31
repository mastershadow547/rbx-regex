--!strict
--!native
--!optimize 2
-- Turns a syntax tree into a compact instruction buffer for the Matcher.
local Types = require("../Shared/Types")
local Op = require("./Opcodes")

type Node = Types.Node
type Program = Types.Program
type Predicate = Types.Predicate

type Instruction = { op: number, flags: number, x: number, y: number, z: number }

local Compiler = {}

local MAX_PROGRAM = 50000
local MAX_EMITS = 200000 -- bounds compile time, even for nodes that emit nothing

-- 256-byte tables are reused between patterns: \w, \d and friends are always
-- the same function, so they only need to be built once
local bitmaps: { [Predicate]: buffer } = setmetatable({}, { __mode = "k" }) :: any

local function bitmap(f: Predicate): buffer
	local cached: buffer? = bitmaps[f]
	if cached then
		return cached
	end
	local bytes: buffer = buffer.create(256)
	for c = 0, 255 do
		if f(c) then
			buffer.writeu8(bytes, c, 1)
		end
	end
	bitmaps[f] = bytes
	return bytes
end

local KINDS: { [string]: number } = {
	A = Op.A,
	z = Op.Z_END,
	Z = Op.Z_LINE,
	bol = Op.BOL,
	eol = Op.EOL,
	b = Op.WORD,
	B = Op.NOT_WORD,
}

-- Shortest and longest match of a node in characters (bounds lookbehind scanning)
local function widths(node: Node): (number, number)
	if node.t == "char" or node.t == "set" then
		return 1, 1
	elseif node.t == "assert" or node.t == "look" then
		return 0, 0
	elseif node.t == "group" or node.t == "atomic" then
		return widths(node.node)
	elseif node.t == "repeat" then
		local low, high = widths(node.node)
		return low * node.min, if high == 0 or node.max == 0 then 0 else high * node.max
	elseif node.t == "seq" then
		local low, high = 0, 0
		for _, item in node.items do
			local a, b = widths(item)
			low += a
			high += b
		end
		return low, high
	elseif node.t == "alt" then
		local low, high = math.huge, 0
		for _, option in node.options do
			local a, b = widths(option)
			low = math.min(low, a)
			high = math.max(high, b)
		end
		return low, high
	end
	return 0, math.huge -- backreference
end

-- If the node always consumes exactly one character and captures nothing,
-- returns a predicate for it. This lets (?:a|b)* use the fast repeat.
local function single(node: Node): Predicate?
	if node.t == "set" then
		return node.f
	elseif node.t == "char" then
		local want = node.c
		return function(c: number)
			return c == want
		end
	elseif node.t == "seq" and #node.items == 1 then
		return single(node.items[1])
	elseif node.t == "alt" then
		local parts: { Predicate } = {}
		for _, option in node.options do
			local f = single(option)
			if not f then
				return nil
			end
			table.insert(parts, f)
		end
		return function(c: number)
			for _, f in parts do
				if f(c) then
					return true
				end
			end
			return false
		end
	end
	return nil
end

-- Longest run of literal characters that every match has to contain
local function requiredText(tree: Node, unicode: boolean): string?
	local best: { string } = {}
	local run: { string } = {}
	local function flush()
		if #run > #best then
			best = table.clone(run)
		end
		table.clear(run)
	end
	local visits = 0
	local function visit(node: Node)
		visits += 1
		if visits > 1000 then
			flush()
			return
		end
		if node.t == "char" then
			table.insert(run, if unicode then utf8.char(node.c) else string.char(node.c))
		elseif node.t == "seq" then
			for _, item in node.items do
				visit(item)
			end
		elseif node.t == "group" or node.t == "atomic" then
			visit(node.node)
		elseif node.t == "repeat" then
			flush()
			if node.min > 0 then
				visit(node.node)
				flush()
			end
		elseif node.t ~= "assert" and node.t ~= "look" then
			flush() -- these consume nothing, everything else breaks the run
		end
	end
	visit(tree)
	flush()
	return if #best > 0 then table.concat(best) else nil
end

function Compiler.compile(tree: Node, groupCount: number, unicode: boolean): Program
	local size, emits = 0, 0
	local registers = groupCount -- 1..groupCount hold group starts

	-- every program shares one set table
	local sets: { buffer } = {}
	local wide: { Predicate } = {}
	local setIds: { [Predicate]: number } = {}

	local function setId(f: Predicate): number
		local existing: number? = setIds[f]
		if existing then
			return existing
		end
		local id: number = #sets + 1
		sets[id] = bitmap(f)
		wide[id] = f
		setIds[f] = id
		return id
	end

	-- A greedy repeat followed by a character it can never consume has no
	-- reason to give characters back, so it needs no backtrack entry.
	local function makePossessive(list: { Instruction })
		for i, ins in list do
			if ins.op == Op.GREEDY then
				local j = i + 1
				while list[j].op == Op.MARK or list[j].op == Op.CLOSE do
					j += 1
				end
				if list[j].op == Op.CHAR and not wide[ins.z](list[j].x) then
					ins.flags = 1
				end
			end
		end
	end

	local function program(root: Node): Program
		local list: { Instruction } = {}
		local subs: { Program } = {}
		local captures = false

		local function add(op: number, x: number?, y: number?): Instruction
			size += 1
			if size > MAX_PROGRAM then
				error("regex: pattern is too large", 0)
			end
			local ins: Instruction = { op = op, flags = 0, x = x or 0, y = y or 0, z = 0 }
			table.insert(list, ins)
			return ins
		end
		local function here(): number
			return #list * Op.SIZE -- byte offset of the next instruction
		end

		local function branch(split: Instruction, greedy: boolean, body: number, out: number)
			split.x = if greedy then body else out
			split.y = if greedy then out else body
		end

		local function repeatOne(f: Predicate, min: number, max: number, greedy: boolean, possessive: boolean)
			local ins = add(if greedy then Op.GREEDY else Op.LAZY, min, math.min(max, Op.INFINITE))
			ins.z = setId(f)
			ins.flags = if possessive then 1 else 0
		end

		local function sub(node: Node): number
			local compiled = program(node)
			captures = captures or compiled.captures
			table.insert(subs, compiled)
			return #subs
		end

		local function emit(node: Node)
			emits += 1
			if emits > MAX_EMITS then
				error("regex: pattern is too large", 0)
			end

			if node.t == "char" then
				add(Op.CHAR, node.c)
			elseif node.t == "set" then
				add(Op.SET, setId(node.f))
			elseif node.t == "assert" then
				add(Op.ASSERT, KINDS[node.kind])
			elseif node.t == "seq" then
				for _, item in node.items do
					emit(item)
				end
			elseif node.t == "group" then
				captures = true
				add(Op.MARK, node.index)
				emit(node.node)
				add(Op.CLOSE, node.index)
			elseif node.t == "alt" then
				local f = single(node)
				if f then
					add(Op.SET, setId(f))
					return
				end
				local jumps: { Instruction } = {}
				for i, option in node.options do
					if i < #node.options then
						local split = add(Op.SPLIT)
						split.x = here()
						emit(option)
						table.insert(jumps, add(Op.JUMP))
						split.y = here()
					else
						emit(option)
					end
				end
				for _, jump in jumps do
					jump.x = here()
				end
			elseif node.t == "backref" then
				add(Op.BACKREF, node.ref).flags = if node.ci then 1 else 0
			elseif node.t == "atomic" then
				-- a++ and friends need no sub-program
				local inner = node.node
				if inner.t == "repeat" and inner.greedy then
					local f = single(inner.node)
					if f then
						repeatOne(f, inner.min, inner.max, true, true)
						return
					end
				end
				add(Op.ATOMIC, sub(inner))
			elseif node.t == "look" then
				local low, high = 0, 0
				if not node.ahead then
					low, high = widths(node.node)
				end
				local ins = add(Op.LOOK, sub(node.node), math.min(high, Op.INFINITE))
				ins.z = math.min(low, Op.INFINITE)
				ins.flags = (if node.ahead then 1 else 0) + (if node.neg then 2 else 0)
			elseif node.t == "repeat" then
				local inner, min, max, greedy = node.node, node.min, node.max, node.greedy

				-- fast path: repeating a single character
				local f = single(inner)
				if f then
					repeatOne(f, min, max, greedy, false)
					return
				end

				for _ = 1, min do
					emit(inner)
				end

				if max == math.huge then
					registers += 1
					local register = registers
					local top = here()
					local split = add(Op.SPLIT)
					local body = here()
					add(Op.MARK, register)
					emit(inner)
					local check = add(Op.CHECK, register) -- leave the loop on an empty iteration
					add(Op.JUMP, top)
					check.y = here()
					branch(split, greedy, body, here())
				else
					local splits: { { split: Instruction, body: number } } = {}
					for _ = 1, max - min do
						local split = add(Op.SPLIT)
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
		add(Op.MATCH)
		makePossessive(list)

		local code = buffer.create(#list * Op.SIZE)
		for i, ins in list do
			local at = (i - 1) * Op.SIZE
			buffer.writeu8(code, at, ins.op)
			buffer.writeu8(code, at + 1, ins.flags)
			buffer.writeu32(code, at + 4, ins.x)
			buffer.writeu32(code, at + 8, ins.y)
			buffer.writeu32(code, at + 12, ins.z)
		end

		return {
			code = code,
			sets = sets,
			wide = wide,
			subs = subs,
			captures = captures,
			registers = 0,
			anchored = false,
		}
	end

	local root = program(tree)
	root.registers = registers
	local code = root.code

	-- the literal text at the start of the program, ignoring group boundaries
	local prefix: { string } = {}
	local pc = 0
	while true do
		local op = buffer.readu8(code, pc)
		if op == Op.CHAR then
			local c = buffer.readu32(code, pc + 4)
			table.insert(prefix, if unicode then utf8.char(c) else string.char(c))
		elseif op ~= Op.MARK and op ~= Op.CLOSE then
			if #prefix == 0 and op == Op.ASSERT and buffer.readu32(code, pc + 4) == Op.A then
				root.anchored = true
			end
			break
		end
		pc += Op.SIZE
	end
	if #prefix > 0 then
		root.prefix = table.concat(prefix)
	end

	local required = requiredText(tree, unicode)
	if required ~= root.prefix then
		root.required = required
	end

	if not root.prefix and not root.anchored then
		-- which characters can a match start with?
		local first = buffer.create(256)
		local found: { Predicate } = {} -- the same test, for code points above 255
		local todo: { number } = { 0 }
		local seen: { [number]: boolean } = {}
		local known = true

		local function include(id: number)
			table.insert(found, wide[id])
			for c = 0, 255 do
				if buffer.readu8(sets[id], c) == 1 then
					buffer.writeu8(first, c, 1)
				end
			end
		end

		while known and #todo > 0 do
			local at = table.remove(todo) :: number
			if seen[at] then
				continue
			end
			seen[at] = true
			local op = buffer.readu8(code, at)
			local x = buffer.readu32(code, at + 4)
			if op == Op.MARK or op == Op.CLOSE or op == Op.ASSERT or op == Op.LOOK then
				table.insert(todo, at + Op.SIZE) -- these consume nothing
			elseif op == Op.JUMP then
				table.insert(todo, x)
			elseif op == Op.SPLIT then
				table.insert(todo, x)
				table.insert(todo, buffer.readu32(code, at + 8))
			elseif op == Op.CHAR then
				if x < 256 then
					buffer.writeu8(first, x, 1)
				end
				table.insert(found, function(c: number)
					return c == x
				end)
			elseif op == Op.SET then
				include(x)
			elseif op == Op.GREEDY or op == Op.LAZY then
				include(buffer.readu32(code, at + 12))
				if x == 0 then
					table.insert(todo, at + Op.SIZE)
				end
			else
				known = false -- the match could be empty, or we cannot tell
			end
		end

		if known then
			root.first = first
			root.firstWide = function(c: number): boolean
				for _, f in found do
					if f(c) then
						return true
					end
				end
				return false
			end
		end
	end

	return root
end

return table.freeze(Compiler)
