--!strict
--!native
--!optimize 2
--[[
	Regex for Luau. This folder syncs as one ModuleScript with CharSets, Parser, Compiler and
	Matcher as children.

	local Regex = require(game.ReplicatedStorage.Regex)
	local re = Regex.new([=[(\d+)-(\d+)]=])
	print(re:match("10-20").groups[2]) --> 20

	Flags: i (ignore case), m (multiline), s (dot matches newline),
	       x (extended), u (UTF-8 mode)
]]
local Parser = require("@self/Parsing/Parser")
local Compiler = require("@self/Engine/Compiler")
local Matcher = require("@self/Engine/Matcher")
local Types = require("@self/Shared/Types")

export type Match = Types.Match
export type Options = Types.Options
export type Replacement = string | (match: Match) -> (string | number)?

type Input = Types.Input
type Budget = Types.Budget

type Data = {
	pattern: string,
	flags: string,
	unicode: boolean,
	groupCount: number,
	names: { [string]: number },
	program: Types.Program,
	maxSteps: number,
	maxSubjectLength: number,
}

local Regex = {}
Regex.__index = Regex

export type Regex = typeof(setmetatable({} :: Data, Regex))

local DEFAULT_STEPS = 5_000_000
local DEFAULT_SUBJECT = 1_000_000
local DEFAULT_PATTERN = 1_000

local function positive(value: any, default: number, name: string): number
	if value == nil then return default end
	-- value ~= value rejects NaN, which would silently disable a limit
	if type(value) ~= "number" or value ~= value or value < 1 then
		error(`regex: {name} must be a positive number`, 3)
	end
	return value
end

function Regex.new(pattern: string, flags: string?, options: Options?): Regex
	if type(pattern) ~= "string" then error("regex: pattern must be a string", 2) end
	if flags ~= nil and type(flags) ~= "string" then error("regex: flags must be a string", 2) end
	local opts: Options = options or {}
	if #pattern > positive(opts.maxPatternLength, DEFAULT_PATTERN, "maxPatternLength") then
		error("regex: pattern is too long", 2)
	end

	local set: Types.Flags = {}
	for f in string.gmatch(flags or "", ".") do
		if f == "i" then set.i = true
		elseif f == "m" then set.m = true
		elseif f == "s" then set.s = true
		elseif f == "x" then set.x = true
		elseif f == "u" then set.u = true
		else error(`regex: unknown flag '{f}'`, 2) end
	end
	local unicode = set.u == true
	local tree, groupCount, names = Parser.parse(pattern, set, unicode)

	local data: Data = {
		pattern = pattern,
		flags = flags or "",
		unicode = unicode,
		groupCount = groupCount,
		names = table.freeze(names),
		program = Compiler.compile(tree),
		maxSteps = positive(opts.maxSteps, DEFAULT_STEPS, "maxSteps"),
		maxSubjectLength = positive(opts.maxSubjectLength, DEFAULT_SUBJECT, "maxSubjectLength"),
	}
	local self = setmetatable(data, Regex)
	table.freeze(self :: any)
	return self
end

-- Like new, but returns (nil, message) instead of erroring
function Regex.tryNew(pattern: string, flags: string?, options: Options?): (Regex?, string?)
	local ok, result = pcall(Regex.new, pattern, flags, options)
	if ok then return result, nil end
	return nil, tostring(result)
end

local function prepare(self: Regex, subject: string): Input
	if type(subject) ~= "string" then error("regex: subject must be a string", 3) end
	if #subject > self.maxSubjectLength then error("regex: subject is too long", 3) end

	if not self.unicode then
		return { text = subject, codes = buffer.fromstring(subject), offsets = nil, n = #subject }
	end

	local length = utf8.len(subject)
	if not length then error("regex: subject is not valid UTF-8", 3) end
	local codes = buffer.create(length * 4)
	local offsets = buffer.create((length + 1) * 4)
	local i = 0
	for byte, code in utf8.codes(subject) do
		buffer.writeu32(codes, i * 4, code)
		buffer.writeu32(offsets, i * 4, byte)
		i += 1
	end
	buffer.writeu32(offsets, i * 4, #subject + 1)
	return { text = subject, codes = codes, offsets = offsets, n = length }
end

local function toByte(input: Input, index: number): number
	local offsets = input.offsets
	return if offsets then buffer.readu32(offsets, index * 4 - 4) else index
end

local function toIndex(input: Input, init: number?): number
	local byte = init or 1
	if byte ~= byte or byte % 1 ~= 0 then error("regex: init must be a whole number", 3) end
	if byte < 0 then byte = #input.text + byte + 1 end
	byte = math.max(byte, 1)
	if byte > #input.text + 1 then return input.n + 2 end
	if not input.offsets then return byte end
	-- binary search for the first character at or after `byte`
	local low, high = 1, input.n + 1
	while low < high do
		local middle = (low + high) // 2
		if toByte(input, middle) < byte then low = middle + 1 else high = middle end
	end
	return low
end

local function slice(input: Input, from: number, to: number): string
	return string.sub(input.text, toByte(input, from), toByte(input, to) - 1)
end

local function newBudget(self: Regex): Budget
	return { steps = 0, maxSteps = self.maxSteps }
end

-- Returns the Match and the raw capture positions
local function search(self: Regex, input: Input, index: number, budget: Budget): (Match?, { number }?)
	if index > input.n + 1 then return nil, nil end
	local caps = Matcher.search(self.program, input, index, self.groupCount, budget)
	if not caps then return nil, nil end

	local groups: { [number]: string } = {}
	local named: { [string]: string } = {}
	for i = 1, self.groupCount do
		local from, to = caps[i * 2 + 1], caps[i * 2 + 2]
		if from ~= 0 and to ~= 0 then groups[i] = slice(input, from, to) end
	end
	for name, i in self.names do
		named[name] = groups[i]
	end
	local match: Match = {
		value = slice(input, caps[1], caps[2]),
		start = toByte(input, caps[1]),
		finish = toByte(input, caps[2]) - 1, -- inclusive, like string.find
		groups = groups,
		named = named,
		groupCount = self.groupCount,
	}
	return match, caps
end

function Regex.match(self: Regex, subject: string, init: number?): Match?
	local input = prepare(self, subject)
	local match = search(self, input, toIndex(input, init), newBudget(self))
	return match
end

-- Never errors: returns (true, match or nil) or (false, message)
function Regex.tryMatch(self: Regex, subject: string, init: number?): (boolean, Match?, string?)
	local ok, result = pcall(Regex.match, self, subject, init)
	if ok then return true, result, nil end
	return false, nil, tostring(result)
end

function Regex.test(self: Regex, subject: string, init: number?): boolean
	return self:match(subject, init) ~= nil
end

-- Same return shape as string.find: start, finish, ...captures
function Regex.find(self: Regex, subject: string, init: number?): (number?, number?, ...string?)
	local m = self:match(subject, init)
	if not m then return nil, nil end
	return m.start, m.finish, table.unpack(m.groups :: { string }, 1, self.groupCount)
end

-- One budget covers the whole iteration, so many matches cannot add up unbounded
local function iterate(self: Regex, input: Input): () -> Match?
	local index = 1
	local budget = newBudget(self)
	return function(): Match?
		local match, caps = search(self, input, index, budget)
		if not match or not caps then
			index = input.n + 2
			return nil
		end
		-- step forward after an empty match so we never loop forever
		index = if caps[2] == caps[1] then caps[2] + 1 else caps[2]
		return match
	end
end

function Regex.gmatch(self: Regex, subject: string): () -> Match?
	return iterate(self, prepare(self, subject))
end

function Regex.matchAll(self: Regex, subject: string): { Match }
	local results: { Match } = {}
	local nextMatch = self:gmatch(subject)
	while true do
		local match = nextMatch()
		if not match then return results end
		table.insert(results, match)
	end
end

-- $0 or $& = whole match, $1 = group, ${name} or ${1} = group, $$ = "$"
local function expand(template: string, match: Match): string
	local out: { string } = {}
	local i = 1
	while i <= #template do
		local c = string.sub(template, i, i)
		if c ~= "$" then
			table.insert(out, c)
			i += 1
			continue
		end
		local rest = string.sub(template, i + 1)
		local digits = string.match(rest, "^%d+")
		local name = string.match(rest, "^{([%w_]+)}")
		if string.sub(rest, 1, 1) == "$" then
			table.insert(out, "$")
			i += 2
		elseif string.sub(rest, 1, 1) == "&" then
			table.insert(out, match.value)
			i += 2
		elseif digits and (tonumber(digits) :: number) <= match.groupCount then
			local index = tonumber(digits) :: number
			table.insert(out, if index == 0 then match.value else match.groups[index] or "")
			i += 1 + #digits
		elseif name then
			local index = tonumber(name)
			local value: string?
			if index == 0 then
				value = match.value
			elseif index then
				value = match.groups[index]
			else
				value = match.named[name]
			end
			table.insert(out, value or "")
			i += 3 + #name
		else
			table.insert(out, "$")
			i += 1
		end
	end
	return table.concat(out)
end

-- replacement: a template string, or a function (nil keeps the match).
-- Returns the new string and the number of replacements.
function Regex.replace(self: Regex, subject: string, replacement: Replacement, limit: number?): (string, number)
	if type(replacement) ~= "string" and type(replacement) ~= "function" then
		error("regex: replacement must be a string or function", 2)
	end
	local nextMatch = iterate(self, prepare(self, subject))
	local out: { string } = {}
	local last, count = 1, 0
	while not limit or count < limit do
		local match = nextMatch()
		if not match then break end
		table.insert(out, string.sub(subject, last, match.start - 1))
		if type(replacement) == "function" then
			local result = replacement(match)
			table.insert(out, if result == nil then match.value else tostring(result))
		else
			table.insert(out, expand(replacement, match))
		end
		last = match.finish + 1
		count += 1
	end
	table.insert(out, string.sub(subject, last))
	return table.concat(out), count
end

-- Splits on matches. Captured groups are included in the result (like JavaScript).
function Regex.split(self: Regex, subject: string, limit: number?): { string }
	local nextMatch = iterate(self, prepare(self, subject))
	local parts: { string } = {}
	local last, splits = 1, 0
	while not limit or splits < limit do
		local match = nextMatch()
		if not match then break end
		if match.value == "" and (match.start == 1 or match.start > #subject) then continue end
		table.insert(parts, string.sub(subject, last, match.start - 1))
		for i = 1, self.groupCount do table.insert(parts, match.groups[i] or "") end
		last = match.finish + 1
		splits += 1
	end
	table.insert(parts, string.sub(subject, last))
	return parts
end

-- Makes any string safe to put inside a pattern
function Regex.escape(text: string): string
	if type(text) ~= "string" then error("regex: escape expects a string", 2) end
	return (string.gsub(text, "[\\%^%$%.|%?%*%+%(%)%[%]{}%-#%s]", function(c)
		if c == "\n" then return "\\n" end
		if c == "\r" then return "\\r" end
		if c == "\t" then return "\\t" end
		if c == "\f" then return "\\f" end
		if c == "\v" then return "\\v" end
		return "\\" .. c
	end))
end

return table.freeze(Regex)
