--!strict
--!native
--!optimize 2
-- Character predicates. Every "set" is a function (code: number) -> boolean.
local Types = require("./Types")

local CharSets = {}

function CharSets.digit(c: number): boolean
	return c >= 48 and c <= 57
end
function CharSets.upper(c: number): boolean
	return c >= 65 and c <= 90
end
function CharSets.lower(c: number): boolean
	return c >= 97 and c <= 122
end
function CharSets.alpha(c: number): boolean
	return CharSets.upper(c) or CharSets.lower(c)
end
function CharSets.alnum(c: number): boolean
	return CharSets.alpha(c) or CharSets.digit(c)
end
function CharSets.word(c: number): boolean
	return CharSets.alnum(c) or c == 95
end
function CharSets.space(c: number): boolean
	return c == 32 or (c >= 9 and c <= 13)
end
function CharSets.blank(c: number): boolean
	return c == 32 or c == 9
end
function CharSets.cntrl(c: number): boolean
	return c < 32 or c == 127
end
function CharSets.graph(c: number): boolean
	return c > 32 and c < 127
end
function CharSets.print(c: number): boolean
	return c >= 32 and c < 127
end
function CharSets.punct(c: number): boolean
	return CharSets.graph(c) and not CharSets.alnum(c)
end
function CharSets.xdigit(c: number): boolean
	return CharSets.digit(c) or (c >= 65 and c <= 70) or (c >= 97 and c <= 102)
end
function CharSets.ascii(c: number): boolean
	return c < 128
end

function CharSets.negate(f: Types.Predicate): Types.Predicate
	return function(c: number)
		return not f(c)
	end
end

-- ASCII case swap (case-insensitive matching is ASCII only)
function CharSets.swap(c: number): number
	if c >= 65 and c <= 90 then
		return c + 32
	end
	if c >= 97 and c <= 122 then
		return c - 32
	end
	return c
end

export type Item = Types.Predicate | { number } -- a predicate or a { lo, hi } range

function CharSets.build(items: { Item }, negated: boolean, ignoreCase: boolean): Types.Predicate
	local function has(c: number): boolean
		for _, item in items do
			if type(item) == "function" then
				if item(c) then
					return true
				end
			elseif c >= item[1] and c <= item[2] then
				return true
			end
		end
		return false
	end
	return function(c: number): boolean
		local found = has(c) or (ignoreCase and has(CharSets.swap(c)))
		return found ~= negated
	end
end

-- the only names allowed in [[:name:]]
CharSets.posix = table.freeze({
	digit = CharSets.digit,
	upper = CharSets.upper,
	lower = CharSets.lower,
	alpha = CharSets.alpha,
	alnum = CharSets.alnum,
	word = CharSets.word,
	space = CharSets.space,
	blank = CharSets.blank,
	cntrl = CharSets.cntrl,
	graph = CharSets.graph,
	print = CharSets.print,
	punct = CharSets.punct,
	xdigit = CharSets.xdigit,
	ascii = CharSets.ascii,
} :: { [string]: Types.Predicate })

return table.freeze(CharSets)
