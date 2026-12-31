--!strict
--!native
--!optimize 2
--[[
	Regex for Luau. This folder syncs as one ModuleScript with CharSets, Parser, Compiler and
	Matcher and Opcodes as children.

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
export type Replacement = string | (match: Match) -> (string | number | boolean)?

type Input = Types.Input
type Budget = Types.Budget
type Program = Types.Program

type Data = {
	pattern: string,
	flags: string,
	unicode: boolean,
	groupCount: number,
	names: { [string]: number },
	maxSteps: number,
	maxSubjectLength: number,
}

local Regex = {}
Regex.__index = Regex

export type Regex = typeof(setmetatable({} :: Data, Regex))

-- compiled programs are kept private, so callers cannot modify them
local programs: { [any]: Program } = setmetatable({}, { __mode = "k" }) :: any

local DEFAULT_STEPS = 10_000_000
local DEFAULT_SUBJECT = 1_000_000
local DEFAULT_PATTERN = 1_000
local MAX_BYTES = 0x3FFFFFFF -- positions are stored as u32

local OPTION_NAMES = { maxSteps = true, maxSubjectLength = true, maxPatternLength = true }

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
	if options ~= nil and type(options) ~= "table" then error("regex: options must be a table", 2) end
	local opts: Options = options or {}
	-- a misspelled limit would otherwise be silently ignored
	for key in opts :: any do
		if not OPTION_NAMES[key] then error(`regex: unknown option '{key}'`, 2) end
	end
	if #pattern > positive(opts.maxPatternLength, DEFAULT_PATTERN, "maxPatternLength") then
		error("regex: pattern is too long", 2)
	end
	local maxSteps = positive(opts.maxSteps, DEFAULT_STEPS, "maxSteps")
	local maxSubjectLength = positive(opts.maxSubjectLength, DEFAULT_SUBJECT, "maxSubjectLength")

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
		maxSteps = maxSteps,
		maxSubjectLength = math.min(maxSubjectLength, MAX_BYTES),
	}
	local self = setmetatable(data, Regex)
	programs[self] = Compiler.compile(tree, groupCount, unicode)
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
	if not programs[self] then error("regex: not a Regex object (call methods with ':')", 3) end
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
		buffer.writeu32(codes, i, code)
		buffer.writeu32(offsets, i, byte)
		i += 4
	end
	buffer.writeu32(offsets, i, #subject + 1)
	return { text = subject, codes = codes, offsets = offsets, n = length }
end

local function toByte(input: Input, index: number): number
	local offsets = input.offsets
	return if offsets then buffer.readu32(offsets, index * 4 - 4) else index
end

local function toIndex(input: Input, init: number?): number
	if init == nil then return 1 end
	-- the middle test also rejects infinities and NaN
	if type(init) ~= "number" or init % 1 ~= 0 then error("regex: init must be a whole number", 3) end
	local byte = init
	if byte < 0 then byte = #input.text + byte + 1 end
	byte = math.max(byte, 1)
	if byte > #input.text + 1 then return input.n + 2 end
	return Matcher.indexOf(input, byte)
end

local function newBudget(self: Regex): Budget
	return { steps = 0, maxSteps = self.maxSteps }
end

local function search(self: Regex, input: Input, index: number, budget: Budget, cache: Matcher.Cache?): buffer?
	return Matcher.search(programs[self], input, index, self.groupCount, budget, cache)
end

local function groupText(input: Input, caps: buffer, group: number): string?
	local from = buffer.readu32(caps, group * 8)
	if from == 0 then return nil end
	local to = buffer.readu32(caps, group * 8 + 4)
	return string.sub(input.text, toByte(input, from), toByte(input, to) - 1)
end

local function toMatch(self: Regex, input: Input, caps: buffer): Match
	local groups: { [number]: string } = {}
	local named: { [string]: string } = {}
	for i = 1, self.groupCount do
		groups[i] = groupText(input, caps, i) :: string
	end
	for name, i in self.names :: { [string]: number } do
		named[name] = groups[i]
	end
	local from, to = buffer.readu32(caps, 0), buffer.readu32(caps, 4)
	return {
		value = groupText(input, caps, 0) :: string,
		start = toByte(input, from),
		finish = toByte(input, to) - 1, -- inclusive, like string.find
		groups = groups,
		named = named,
		groupCount = self.groupCount,
	}
end

function Regex.match(self: Regex, subject: string, init: number?): Match?
	local input = prepare(self, subject)
	local caps = search(self, input, toIndex(input, init), newBudget(self))
	return if caps then toMatch(self, input, caps) else nil
end

-- Never errors: returns (true, match or nil) or (false, nil, message)
function Regex.tryMatch(self: Regex, subject: string, init: number?): (boolean, Match?, string?)
	local ok, result = pcall(Regex.match, self, subject, init)
	if ok then return true, result, nil end
	return false, nil, tostring(result)
end

-- Cheaper than match: builds no strings or tables for the result
function Regex.test(self: Regex, subject: string, init: number?): boolean
	local input = prepare(self, subject)
	return search(self, input, toIndex(input, init), newBudget(self)) ~= nil
end

-- Same return shape as string.find: start, finish, ...captures
function Regex.find(self: Regex, subject: string, init: number?): (number?, number?, ...string?)
	local input = prepare(self, subject)
	local caps = search(self, input, toIndex(input, init), newBudget(self))
	if not caps then return nil, nil end
	local start = toByte(input, buffer.readu32(caps, 0))
	local finish = toByte(input, buffer.readu32(caps, 4)) - 1
	local count = self.groupCount
	if count == 0 then return start, finish end
	if count > 7000 then error("regex: too many groups for find, use match instead", 2) end
	local groups = table.create(count) :: { string }
	for i = 1, count do
		groups[i] = groupText(input, caps, i) :: string
	end
	return start, finish, table.unpack(groups, 1, count)
end

-- One budget covers the whole iteration, so many matches cannot add up unbounded
local function iterate(self: Regex, input: Input): () -> Match?
	local index = 1
	local budget = newBudget(self)
	local cache: Matcher.Cache = { requiredAt = 0 }
	return function(): Match?
		local caps = search(self, input, index, budget, cache)
		if not caps then
			index = input.n + 2
			return nil
		end
		local from, to = buffer.readu32(caps, 0), buffer.readu32(caps, 4)
		-- step forward after an empty match so we never loop forever
		index = if to == from then to + 1 else to
		return toMatch(self, input, caps)
	end
end

function Regex.gmatch(self: Regex, subject: string): () -> Match?
	return iterate(self, prepare(self, subject))
end

function Regex.matchAll(self: Regex, subject: string): { Match }
	local results: { Match } = {}
	local nextMatch = iterate(self, prepare(self, subject))
	while true do
		local match = nextMatch()
		if not match then return results end
		table.insert(results, match)
	end
end

-- A template is parsed once per replace call into literal text and references.
-- $0 or $& = whole match, $1 = group, ${name} or ${1} = group, $$ = "$"
type Part = string | { key: number | string }

local function parseTemplate(template: string, groupCount: number): { Part }
	local parts: { Part } = {}
	local i = 1
	while i <= #template do
		local dollar = string.find(template, "$", i, true)
		if not dollar then
			table.insert(parts, string.sub(template, i))
			break
		end
		if dollar > i then
			table.insert(parts, string.sub(template, i, dollar - 1))
		end
		local after = string.sub(template, dollar + 1, dollar + 1)
		local digits = string.match(template, "^%d+", dollar + 1)
		local name = string.match(template, "^{([%w_]+)}", dollar + 1)
		if after == "$" then
			table.insert(parts, "$")
			i = dollar + 2
		elseif after == "&" then
			table.insert(parts, { key = 0 })
			i = dollar + 2
		elseif digits and (tonumber(digits) :: number) <= groupCount then
			table.insert(parts, { key = tonumber(digits) :: number })
			i = dollar + 1 + #digits
		elseif name then
			local number = if string.match(name, "^%d+$") then tonumber(name) else nil
			table.insert(parts, { key = number or name })
			i = dollar + 3 + #name
		else
			table.insert(parts, "$")
			i = dollar + 1
		end
	end
	return parts
end

local function checkLimit(limit: number?): number
	if limit == nil then return math.huge end
	if type(limit) ~= "number" or limit ~= limit or limit < 0 then
		error("regex: limit must be a number, 0 or more", 3)
	end
	return limit
end

-- replacement: a template string, or a function (nil or false keeps the match).
-- Returns the new string and the number of replacements.
function Regex.replace(self: Regex, subject: string, replacement: Replacement, limit: number?): (string, number)
	if type(replacement) ~= "string" and type(replacement) ~= "function" then
		error("regex: replacement must be a string or function", 2)
	end
	local most = checkLimit(limit)
	local nextMatch = iterate(self, prepare(self, subject))
	local template = if type(replacement) == "string" then parseTemplate(replacement, self.groupCount) else nil
	local out: { string } = {}
	local last, count = 1, 0
	while count < most do
		local match = nextMatch()
		if not match then break end
		table.insert(out, string.sub(subject, last, match.start - 1))
		if template then
			for _, part in template do
				if type(part) == "string" then
					table.insert(out, part)
				else
					local key = part.key
					local value: string?
					if key == 0 then
						value = match.value
					elseif type(key) == "number" then
						value = match.groups[key]
					else
						value = match.named[key]
					end
					table.insert(out, value or "")
				end
			end
		else
			local result: any = (replacement :: any)(match)
			table.insert(out, if result then tostring(result) else match.value)
		end
		last = match.finish + 1
		count += 1
	end
	table.insert(out, string.sub(subject, last))
	return table.concat(out), count
end

-- Splits on matches. Captured groups are included in the result (like JavaScript).
function Regex.split(self: Regex, subject: string, limit: number?): { string }
	local most = checkLimit(limit)
	local nextMatch = iterate(self, prepare(self, subject))
	local parts: { string } = {}
	local last, splits = 1, 0
	while splits < most do
		local match = nextMatch()
		if not match then break end
		-- an empty match at either end, or touching the previous one, splits nothing
		if match.finish < match.start and (match.start == last or match.start > #subject) then continue end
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
