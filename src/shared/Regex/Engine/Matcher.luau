--!strict
--!native
--!optimize 2
-- Backtracking virtual machine. Uses its own stack, so long inputs cannot
-- overflow the Luau call stack. Capture and register value 0 means "unset".
local CharSets = require("../Shared/CharSets")
local Types = require("../Shared/Types")

type Program = Types.Program
type Input = Types.Input
type Budget = Types.Budget

-- parallel arrays avoid allocating a table per backtrack point
type Stack = { kind: { number }, a: { number }, b: { number }, c: { number } }

type State = {
	input: Input,
	caps: { number },
	regs: { number },
	slots: number,
	budget: Budget,
	stacks: { Stack }, -- one per nesting level of atomic/lookaround
}

local Matcher = {}

local ALT, CAP, REG, GREEDY, LAZY = 1, 2, 3, 4, 5
local MAX_STACK = 1_000_000

local isWord = CharSets.word
local readu8, readu32 = buffer.readu8, buffer.readu32

local function charge(budget: Budget, amount: number)
	budget.steps += amount
	if budget.steps > budget.maxSteps then
		error("regex: step limit exceeded (pattern is too expensive for this input)", 0)
	end
end

local function assertion(kind: Types.AssertKind, input: Input, pos: number): boolean
	-- pos is the index of the next character (1 .. n+1)
	local codes, n, wide = input.codes, input.n, input.offsets ~= nil
	local function at(i: number): number
		return if wide then readu32(codes, i * 4 - 4) else readu8(codes, i - 1)
	end
	if kind == "A" then
		return pos == 1
	end
	if kind == "z" then
		return pos == n + 1
	end
	if kind == "Z" then
		return pos == n + 1 or (pos == n and at(n) == 10)
	end
	if kind == "bol" then
		return pos == 1 or at(pos - 1) == 10
	end
	if kind == "eol" then
		return pos == n + 1 or at(pos) == 10
	end
	local before = pos > 1 and isWord(at(pos - 1))
	local after = pos <= n and isWord(at(pos))
	if kind == "b" then
		return before ~= after
	end
	return before == after -- "B"
end

-- Returns the end position of a match, or nil.
local function run(state: State, code: Program, start: number, requiredEnd: number?, level: number): number?
	local input, caps, regs, budget = state.input, state.caps, state.regs, state.budget
	local codes, n, wide = input.codes, input.n, input.offsets ~= nil

	local stack = state.stacks[level]
	if not stack then
		stack = { kind = {}, a = {}, b = {}, c = {} }
		state.stacks[level] = stack
	end
	local kinds, as, bs, cs = stack.kind, stack.a, stack.b, stack.c
	local top = 0
	local pc = 1
	local pos = start

	local function at(i: number): number
		return if wide then readu32(codes, i * 4 - 4) else readu8(codes, i - 1)
	end

	local function push(kind: number, a: number, b: number, c: number)
		top += 1
		if top > MAX_STACK then
			error("regex: backtrack stack is full", 0)
		end
		kinds[top], as[top], bs[top], cs[top] = kind, a, b, c
	end

	while true do
		local ins = code[pc]
		local op = ins.op
		local ok = true

		if op == "char" then
			if pos <= n and at(pos) == ins.x then
				pos += 1
				pc += 1
			else
				ok = false
			end
		elseif op == "set" then
			if pos <= n and (ins.f :: Types.Predicate)(at(pos)) then
				pos += 1
				pc += 1
			else
				ok = false
			end
		elseif op == "split" then
			push(ALT, ins.y, pos, 0)
			pc = ins.x
		elseif op == "jump" then
			pc = ins.x
		elseif op == "save" then
			push(CAP, ins.x, caps[ins.x], 0)
			caps[ins.x] = pos
			pc += 1
		elseif op == "greedy" then
			local f = ins.f :: Types.Predicate
			local p, taken, max = pos, 0, ins.y
			while taken < max and p <= n and f(at(p)) do
				p += 1
				taken += 1
			end
			charge(budget, taken)
			if taken < ins.x then
				ok = false
			else
				pc += 1
				if taken > ins.x then
					push(GREEDY, pc, p, pos + ins.x)
				end
				pos = p
			end
		elseif op == "lazy" then
			local f = ins.f :: Types.Predicate
			local min = ins.x
			local taken = 0
			while taken < min and pos <= n and f(at(pos)) do
				pos += 1
				taken += 1
			end
			charge(budget, taken)
			if taken < min then
				ok = false
			else
				if ins.y > min then
					push(LAZY, pc, pos, ins.y - min)
				end
				pc += 1
			end
		elseif op == "assert" then
			if assertion(ins.kind :: Types.AssertKind, input, pos) then
				pc += 1
			else
				ok = false
			end
		elseif op == "mark" then
			push(REG, ins.x, regs[ins.x] or 0, 0)
			regs[ins.x] = pos
			pc += 1
		elseif op == "check" then
			pc = if regs[ins.x] == pos then ins.y else pc + 1
		elseif op == "backref" then
			local from, to = caps[ins.x * 2 + 1], caps[ins.x * 2 + 2]
			if from == 0 or to == 0 or to < from or pos + (to - from) - 1 > n then
				ok = false
			else
				charge(budget, to - from)
				for i = 0, to - from - 1 do
					local x, y = at(from + i), at(pos + i)
					if x ~= y and not (ins.flag and CharSets.swap(x) == y) then
						ok = false
						break
					end
				end
				if ok then
					pos += to - from
					pc += 1
				end
			end
		elseif op == "atomic" or op == "look" then
			charge(budget, 1 + state.slots)
			local sub = ins.sub :: Program
			local before = table.clone(caps)
			local result: number? = nil
			if op == "atomic" or ins.flag then
				result = run(state, sub, pos, nil, level + 1)
			else
				-- lookbehind: try each start position that could end here
				for from = pos, math.max(1, pos - ins.x), -1 do
					charge(budget, 1)
					result = run(state, sub, from, pos, level + 1)
					if result then
						break
					end
				end
			end
			if op == "look" and ins.neg then
				-- discard anything the lookaround captured
				for slot = 3, state.slots do
					caps[slot] = before[slot]
				end
				if result then
					ok = false
				else
					pc += 1
				end
			elseif result then
				for slot = 3, state.slots do
					if caps[slot] ~= before[slot] then
						push(CAP, slot, before[slot], 0)
					end
				end
				if op == "atomic" then
					pos = result
				end
				pc += 1
			else
				-- a failed body may leave captures behind
				for slot = 3, state.slots do
					caps[slot] = before[slot]
				end
				ok = false
			end
		elseif op == "match" then
			if requiredEnd == nil or pos == requiredEnd then
				return pos
			end
			ok = false
		end

		if not ok then
			-- backtrack to the most recent choice point
			while true do
				if top == 0 then
					return nil
				end
				local kind = kinds[top]
				if kind == CAP then
					caps[as[top]] = bs[top]
					top -= 1
				elseif kind == REG then
					regs[as[top]] = bs[top]
					top -= 1
				elseif kind == ALT then
					pc, pos = as[top], bs[top]
					top -= 1
					break
				elseif kind == GREEDY then
					pc = as[top]
					pos = bs[top] - 1
					bs[top] = pos
					if pos <= cs[top] then
						top -= 1
					end
					break
				else -- LAZY: take one more character
					local where, p, remaining = as[top], bs[top], cs[top]
					top -= 1
					if p <= n and (code[where].f :: Types.Predicate)(at(p)) then
						pos = p + 1
						pc = where + 1
						if remaining > 1 then
							push(LAZY, where, pos, remaining - 1)
						end
						break
					end
				end
			end
			charge(budget, 1)
		end
	end
end

-- Which characters can a match start with? Skipping every other position is
-- much faster than trying to match there.
-- "test" is nil when every position has to be tried
type Filter = { test: Types.Predicate? }

local cache: { [Program]: Filter } = setmetatable({}, { __mode = "k" }) :: any

local function analyse(program: Program): Types.Predicate?
	local found: { Types.Predicate } = {}
	local todo: { number } = { 1 }
	local seen: { [number]: boolean } = {} -- each instruction is visited once

	while #todo > 0 do
		local pc = table.remove(todo) :: number
		if seen[pc] then
			continue
		end
		seen[pc] = true

		local ins = program[pc]
		local op = ins.op
		if op == "save" or op == "mark" or op == "assert" or op == "look" then
			table.insert(todo, pc + 1) -- these consume nothing
		elseif op == "jump" then
			table.insert(todo, ins.x)
		elseif op == "split" then
			table.insert(todo, ins.x)
			table.insert(todo, ins.y)
		elseif op == "char" then
			local want = ins.x
			table.insert(found, function(c: number)
				return c == want
			end)
		elseif op == "set" or ((op == "greedy" or op == "lazy") and ins.x > 0) then
			table.insert(found, ins.f :: Types.Predicate)
		else
			return nil -- the match could be empty, or we cannot tell
		end
	end

	local function any(c: number): boolean
		for _, f in found do
			if f(c) then
				return true
			end
		end
		return false
	end

	-- remember the answer for every byte value
	local bytes = buffer.create(256)
	for c = 0, 255 do
		buffer.writeu8(bytes, c, if any(c) then 1 else 0)
	end
	return function(c: number): boolean
		if c < 256 then
			return readu8(bytes, c) == 1
		end
		return any(c)
	end
end

-- Finds the leftmost match starting at or after `init`. Returns the capture
-- array ([1], [2] = whole match; [2g+1], [2g+2] = group g).
function Matcher.search(program: Program, input: Input, init: number, groupCount: number, budget: Budget): { number }?
	local slots = groupCount * 2 + 2
	local caps: { number } = table.create(slots, 0)
	local state: State = {
		input = input,
		caps = caps,
		regs = {},
		slots = slots,
		budget = budget,
		stacks = {},
	}
	local first = program[1]
	local anchored = first.op == "assert" and first.kind == "A"
	-- jump straight to candidate positions when the match starts with a fixed byte
	local needle = if first.op == "char" and not input.offsets then string.char(first.x) else nil

	local entry = cache[program]
	if not entry then
		entry = { test = analyse(program) }
		cache[program] = entry
	end
	local filter = entry.test
	local codes, wide = input.codes, input.offsets ~= nil

	local start = init
	while start <= input.n + 1 do
		if needle then
			local found = string.find(input.text, needle, start, true)
			if not found then
				return nil
			end
			start = found
		end
		if filter and not needle then
			while
				start <= input.n
				and not filter(if wide then readu32(codes, start * 4 - 4) else readu8(codes, start - 1))
			do
				if anchored then
					return nil
				end
				start += 1
			end
			if start > input.n then
				return nil
			end
		end
		for i = 1, slots do
			caps[i] = 0
		end
		charge(budget, 1)
		local finish = run(state, program, start, nil, 1)
		if finish then
			caps[1], caps[2] = start, finish
			return caps
		end
		if anchored then
			break
		end
		start += 1
	end
	return nil
end

return table.freeze(Matcher)
