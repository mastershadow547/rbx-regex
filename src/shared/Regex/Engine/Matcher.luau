--!strict
--!native
--!optimize 2
-- Backtracking virtual machine. Uses its own stack, so long inputs cannot
-- overflow the Luau call stack. Capture and register value 0 means "unset".
local CharSets = require("../Shared/CharSets")
local Types = require("../Shared/Types")
local Op = require("./Opcodes")

type Program = Types.Program
type Input = Types.Input
type Budget = Types.Budget

type State = {
	input: Input,
	caps: buffer, -- u32 start, u32 finish per group; group 0 is the whole match
	regs: buffer, -- u32 per register
	budget: Budget,
}

local Matcher = {}

local CHAR, SET, SPLIT, JUMP, MARK, CLOSE = Op.CHAR, Op.SET, Op.SPLIT, Op.JUMP, Op.MARK, Op.CLOSE
local GREEDY, LAZY, ASSERT, CHECK = Op.GREEDY, Op.LAZY, Op.ASSERT, Op.CHECK
local BACKREF, ATOMIC, LOOK, MATCH = Op.BACKREF, Op.ATOMIC, Op.LOOK, Op.MATCH
local SIZE, INFINITE = Op.SIZE, Op.INFINITE

-- backtrack entry kinds; each entry is u32 kind, a, b, c
local TO_ALT, TO_CAP, TO_REG, TO_GREEDY, TO_LAZY = 1, 2, 3, 4, 5
local ENTRY = 16
local MAX_STACK = 1_000_000 * ENTRY
local START_STACK = 64 * ENTRY
local KEEP_STACK = 65536 * ENTRY -- larger stacks are released after a search

local readu8, readu32, writeu32 = buffer.readu8, buffer.readu32, buffer.writeu32

-- Stacks are reused between searches, one per nesting level of atomic or
-- lookaround. This is safe because a search never yields or calls user code.
local pool: { buffer } = {}

local function exceeded(): never
	error("regex: step limit exceeded (pattern is too expensive for this input)", 0)
end

local function isWord(c: number): boolean
	return (c >= 97 and c <= 122) or (c >= 65 and c <= 90) or (c >= 48 and c <= 57) or c == 95
end

local function assertion(kind: number, codes: buffer, n: number, wide: boolean, pos: number): boolean
	-- pos is the index of the next character (1 .. n+1)
	local function at(i: number): number
		return if wide then readu32(codes, i * 4 - 4) else readu8(codes, i - 1)
	end
	if kind == Op.A then
		return pos == 1
	elseif kind == Op.Z_END then
		return pos == n + 1
	elseif kind == Op.Z_LINE then
		return pos == n + 1 or (pos == n and at(n) == 10)
	elseif kind == Op.BOL then
		return pos == 1 or at(pos - 1) == 10
	elseif kind == Op.EOL then
		return pos == n + 1 or at(pos) == 10
	end
	local before = pos > 1 and isWord(at(pos - 1))
	local after = pos <= n and isWord(at(pos))
	if kind == Op.WORD then
		return before ~= after
	end
	return before == after
end

-- returns a stack twice as large, with the same contents
local function grow(level: number, stack: buffer): buffer
	local size = buffer.len(stack)
	if size >= MAX_STACK then
		error("regex: backtrack stack is full", 0)
	end
	local bigger = buffer.create(math.min(size * 2, MAX_STACK))
	buffer.copy(bigger, 0, stack)
	pool[level] = bigger
	return bigger
end

-- is character c in set number id?
local function contains(sets: { buffer }, preds: { Types.Predicate }, id: number, c: number): boolean
	if c > 255 then
		return preds[id](c)
	end
	return readu8(sets[id], c) == 1
end

-- Returns the end position of a match, or nil.
local function run(state: State, program: Program, start: number, requiredEnd: number?, level: number): number?
	local input, caps, regs, budget = state.input, state.caps, state.regs, state.budget
	local codes, n, wide = input.codes, input.n, input.offsets ~= nil
	local code, sets, preds = program.code, program.sets, program.wide
	local steps, maxSteps = budget.steps, budget.maxSteps

	local pooled: buffer? = pool[level]
	local stack: buffer = pooled or buffer.create(START_STACK)
	pool[level] = stack
	local top = 0 -- bytes in use
	local pc = 0
	local pos = start

	while true do
		-- every instruction costs a step, so no path can run for free
		steps += 1
		if steps > maxSteps then
			exceeded()
		end

		local op = readu8(code, pc)
		local x = readu32(code, pc + 4)
		local ok = true

		if op == CHAR then
			if pos <= n and (if wide then readu32(codes, pos * 4 - 4) else readu8(codes, pos - 1)) == x then
				pos += 1
				pc += SIZE
			else
				ok = false
			end
		elseif op == SET then
			if
				pos <= n
				and contains(sets, preds, x, if wide then readu32(codes, pos * 4 - 4) else readu8(codes, pos - 1))
			then
				pos += 1
				pc += SIZE
			else
				ok = false
			end
		elseif op == SPLIT then
			if top == buffer.len(stack) then
				stack = grow(level, stack)
			end
			writeu32(stack, top, TO_ALT)
			writeu32(stack, top + 4, readu32(code, pc + 8))
			writeu32(stack, top + 8, pos)
			top += ENTRY
			pc = x
		elseif op == JUMP then
			pc = x
		elseif op == MARK then
			local slot = x * 4
			if top == buffer.len(stack) then
				stack = grow(level, stack)
			end
			writeu32(stack, top, TO_REG)
			writeu32(stack, top + 4, slot)
			writeu32(stack, top + 8, readu32(regs, slot))
			top += ENTRY
			writeu32(regs, slot, pos)
			pc += SIZE
		elseif op == CLOSE then
			-- start and finish are set together, so a backreference inside a
			-- repeated group still sees the previous complete capture
			local slot = x * 8
			if top == buffer.len(stack) then
				stack = grow(level, stack)
			end
			writeu32(stack, top, TO_CAP)
			writeu32(stack, top + 4, slot)
			writeu32(stack, top + 8, readu32(caps, slot))
			writeu32(stack, top + 12, readu32(caps, slot + 4))
			top += ENTRY
			writeu32(caps, slot, readu32(regs, x * 4))
			writeu32(caps, slot + 4, pos)
			pc += SIZE
		elseif op == GREEDY or op == LAZY then
			local max = readu32(code, pc + 8)
			local id = readu32(code, pc + 12)
			local limit = if op == GREEDY then max else x
			local last = math.min(n, pos + limit - 1) -- last position we may take
			local p = pos
			if wide then
				while p <= last and contains(sets, preds, id, readu32(codes, p * 4 - 4)) do
					p += 1
				end
			else
				local set = sets[id]
				while p <= last and readu8(set, readu8(codes, p - 1)) == 1 do
					p += 1
				end
			end
			local taken = p - pos
			steps += taken
			if steps > maxSteps then
				exceeded()
			end
			if taken < x then
				ok = false
			else
				if op == GREEDY then
					if taken > x and readu8(code, pc + 1) == 0 then
						if top == buffer.len(stack) then
							stack = grow(level, stack)
						end
						writeu32(stack, top, TO_GREEDY)
						writeu32(stack, top + 4, pc + SIZE)
						writeu32(stack, top + 8, p)
						writeu32(stack, top + 12, pos + x)
						top += ENTRY
					end
				elseif max > x then
					if top == buffer.len(stack) then
						stack = grow(level, stack)
					end
					writeu32(stack, top, TO_LAZY)
					writeu32(stack, top + 4, pc)
					writeu32(stack, top + 8, p)
					writeu32(stack, top + 12, if max == INFINITE then INFINITE else max - x)
					top += ENTRY
				end
				pos = p
				pc += SIZE
			end
		elseif op == ASSERT then
			if assertion(x, codes, n, wide, pos) then
				pc += SIZE
			else
				ok = false
			end
		elseif op == CHECK then
			pc = if readu32(regs, x * 4) == pos then readu32(code, pc + 8) else pc + SIZE
		elseif op == BACKREF then
			local from, to = readu32(caps, x * 8), readu32(caps, x * 8 + 4)
			local length = to - from
			if from == 0 or pos + length - 1 > n then
				ok = false
			else
				steps += length
				if steps > maxSteps then
					exceeded()
				end
				local ignoreCase = readu8(code, pc + 1) == 1
				for i = 0, length - 1 do
					local a = if wide then readu32(codes, (from + i) * 4 - 4) else readu8(codes, from + i - 1)
					local b = if wide then readu32(codes, (pos + i) * 4 - 4) else readu8(codes, pos + i - 1)
					if a ~= b and not (ignoreCase and CharSets.swap(a) == b) then
						ok = false
						break
					end
				end
				if ok then
					pos += length
					pc += SIZE
				end
			end
		elseif op == ATOMIC or op == LOOK then
			local sub = program.subs[x]
			local flags = readu8(code, pc + 1)
			local ahead, negated = flags % 2 == 1, flags >= 2
			-- only copy the captures if the body is able to change them
			local before: buffer? = nil
			if sub.captures then
				local size = buffer.len(caps)
				local copy = buffer.create(size)
				buffer.copy(copy, 0, caps)
				before = copy
				steps += size // 8
			end

			budget.steps = steps
			local result: number? = nil
			if op == ATOMIC or ahead then
				result = run(state, sub, pos, nil, level + 1)
			else
				-- lookbehind: only start positions that give a possible length
				local longest, shortest = readu32(code, pc + 8), readu32(code, pc + 12)
				for from = pos - shortest, math.max(1, pos - longest), -1 do
					budget.steps += 1
					if budget.steps > maxSteps then
						exceeded()
					end
					result = run(state, sub, from, pos, level + 1)
					if result then
						break
					end
				end
			end
			steps = budget.steps

			if before then
				if result and not negated then
					-- remember changed captures so backtracking can undo them
					for slot = 8, buffer.len(caps) - 8, 8 do
						local a, b = readu32(before, slot), readu32(before, slot + 4)
						if a ~= readu32(caps, slot) or b ~= readu32(caps, slot + 4) then
							if top == buffer.len(stack) then
								stack = grow(level, stack)
							end
							writeu32(stack, top, TO_CAP)
							writeu32(stack, top + 4, slot)
							writeu32(stack, top + 8, a)
							writeu32(stack, top + 12, b)
							top += ENTRY
						end
					end
				else
					buffer.copy(caps, 0, before)
				end
			end

			if (result ~= nil) == negated then
				ok = false
			else
				if op == ATOMIC then
					pos = result :: number
				end
				pc += SIZE
			end
		elseif op == MATCH then
			if requiredEnd == nil or pos == requiredEnd then
				budget.steps = steps
				return pos
			end
			ok = false
		end

		if not ok then
			-- backtrack to the most recent choice point
			while true do
				if top == 0 then
					budget.steps = steps
					return nil
				end
				local entry = top - ENTRY
				local kind = readu32(stack, entry)
				local a = readu32(stack, entry + 4)
				local b = readu32(stack, entry + 8)
				if kind == TO_CAP then
					writeu32(caps, a, b)
					writeu32(caps, a + 4, readu32(stack, entry + 12))
					top = entry
				elseif kind == TO_REG then
					writeu32(regs, a, b)
					top = entry
				elseif kind == TO_ALT then
					pc, pos = a, b
					top = entry
					break
				elseif kind == TO_GREEDY then
					pc = a
					pos = b - 1
					if pos <= readu32(stack, entry + 12) then
						top = entry
					else
						writeu32(stack, entry + 8, pos)
					end
					break
				else -- TO_LAZY: take one more character
					local remaining = readu32(stack, entry + 12)
					top = entry
					local id = readu32(code, a + 12)
					if
						b <= n
						and contains(sets, preds, id, if wide then readu32(codes, b * 4 - 4) else readu8(codes, b - 1))
					then
						pos = b + 1
						pc = a + SIZE
						if remaining > 1 then
							if top == buffer.len(stack) then
								stack = grow(level, stack)
							end
							writeu32(stack, top, TO_LAZY)
							writeu32(stack, top + 4, a)
							writeu32(stack, top + 8, pos)
							writeu32(stack, top + 12, if remaining == INFINITE then INFINITE else remaining - 1)
							top += ENTRY
						end
						break
					end
				end
			end
		end
	end
end

-- binary search for the first character at or after byte position `byte`
function Matcher.indexOf(input: Input, byte: number): number
	local offsets = input.offsets
	if not offsets then
		return byte
	end
	local low, high = 1, input.n + 1
	while low < high do
		local middle = (low + high) // 2
		if readu32(offsets, middle * 4 - 4) < byte then
			low = middle + 1
		else
			high = middle
		end
	end
	return low
end

-- Where the required text was last seen, so that iterating over many matches
-- does not scan the rest of the subject again every time
export type Cache = { requiredAt: number }

-- Finds the leftmost match starting at or after `init`. Returns a buffer of
-- u32 pairs (start, finish) with the whole match first, then each group.
function Matcher.search(
	program: Program,
	input: Input,
	init: number,
	groupCount: number,
	budget: Budget,
	cache: Cache?
): buffer?
	local n, offsets, codes, text = input.n, input.offsets, input.codes, input.text
	if init > n + 1 then
		return nil
	end

	local required = program.required
	if required then
		local byte = if offsets then readu32(offsets, init * 4 - 4) else init
		if not cache or cache.requiredAt < byte then
			local found = string.find(text, required, byte, true)
			if not found then
				return nil
			end
			if cache then
				cache.requiredAt = found
			end
		end
	end

	local caps = buffer.create((groupCount + 1) * 8)
	local state: State = {
		input = input,
		caps = caps,
		regs = buffer.create((program.registers + 1) * 4),
		budget = budget,
	}
	local prefix, first, firstWide = program.prefix, program.first, program.firstWide

	local result: buffer? = nil
	local start = init
	while start <= n + 1 do
		if prefix then
			-- jump straight to the next place the leading text appears
			local byte = if offsets then readu32(offsets, start * 4 - 4) else start
			local found = string.find(text, prefix, byte, true)
			if not found then
				break
			end
			start = if offsets then Matcher.indexOf(input, found) else found
		elseif first then
			if offsets then
				while start <= n do
					local c = readu32(codes, start * 4 - 4)
					if if c < 256 then readu8(first, c) == 1 else (firstWide :: Types.Predicate)(c) then
						break
					end
					start += 1
				end
			else
				while start <= n and readu8(first, readu8(codes, start - 1)) == 0 do
					start += 1
				end
			end
			if start > n then
				break
			end
		end

		-- a failed attempt has already undone every capture and register
		budget.steps += 1
		local finish = run(state, program, start, nil, 1)
		if finish then
			writeu32(caps, 0, start)
			writeu32(caps, 4, finish)
			result = caps
			break
		end
		if program.anchored then
			break
		end
		start += 1
	end

	for level, stack in pool do
		if buffer.len(stack) > KEEP_STACK then
			pool[level] = buffer.create(START_STACK)
		end
	end
	return result
end

return table.freeze(Matcher)
