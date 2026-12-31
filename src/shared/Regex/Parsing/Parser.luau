--!strict
--!native
--!optimize 2
-- Turns a pattern string into a syntax tree.
local CharSets = require("../Shared/CharSets")
local Types = require("../Shared/Types")

type Node = Types.Node
type Flags = Types.Flags

local Parser = {}

local SHORTHAND: { [string]: Types.Predicate } = {
	d = CharSets.digit,
	D = CharSets.negate(CharSets.digit),
	w = CharSets.word,
	W = CharSets.negate(CharSets.word),
	s = CharSets.space,
	S = CharSets.negate(CharSets.space),
	h = CharSets.blank,
	H = CharSets.negate(CharSets.blank),
}
local CONTROL: { [string]: number } = { n = 10, r = 13, t = 9, f = 12, v = 11, e = 27, a = 7 }
local MAX_REPEAT = 10000

function Parser.parse(pattern: string, initialFlags: Flags, unicode: boolean): (Node, number, { [string]: number })
	local flags = initialFlags
	local chars: { string } = {}
	if unicode then
		if not utf8.len(pattern) then
			error("regex: pattern is not valid UTF-8", 0)
		end
		for _, code in utf8.codes(pattern) do
			table.insert(chars, utf8.char(code))
		end
	else
		for i = 1, #pattern do
			table.insert(chars, string.sub(pattern, i, i))
		end
	end

	local pos = 1
	local groupCount = 0
	local names: { [string]: number } = {}
	local backrefs: { Types.Backref } = {}
	local depth = 0

	local function fail(message: string): never
		error(`regex: {message} at position {pos} in /{pattern}/`, 0)
	end
	local function peek(offset: number?): string -- "" at the end
		return chars[pos + (offset or 0)] or ""
	end
	local function take(): string
		local c = chars[pos] or ""
		pos += 1
		return c
	end
	local function eat(text: string): boolean
		for i = 1, #text do
			if chars[pos + i - 1] ~= string.sub(text, i, i) then
				return false
			end
		end
		pos += #text
		return true
	end
	local function codeOf(c: string): number
		if unicode then
			return (utf8.codepoint(c))
		end
		return (string.byte(c))
	end

	local function nextIs(class: string): boolean
		local c = peek()
		return string.find(c, class) ~= nil
	end

	local function literal(code: number): Node
		if flags.i and CharSets.swap(code) ~= code then
			local other = CharSets.swap(code)
			return {
				t = "set",
				f = function(c: number)
					return c == code or c == other
				end,
			}
		end
		return { t = "char", c = code }
	end

	local function readHex(count: number): number
		local digits = ""
		if eat("{") then
			while nextIs("^%x$") do
				digits ..= take()
			end
			if not eat("}") or digits == "" then
				fail("bad \\x{...} or \\u{...} escape")
			end
		else
			for _ = 1, count do
				local c = take()
				if not string.match(c, "^%x$") then
					fail("bad hex escape")
				end
				digits ..= c
			end
		end
		local value = tonumber(digits, 16) :: number
		if value > (if unicode then 0x10FFFF else 0xFF) then
			fail("code point out of range (use the u flag for Unicode)")
		end
		return value
	end

	-- escapes that mean one character, valid inside and outside classes
	local function charEscape(c: string): number
		if CONTROL[c] then
			return CONTROL[c]
		end
		if c == "0" then
			return 0
		end
		if c == "x" then
			return readHex(2)
		end
		if c == "u" then
			return readHex(4)
		end
		if string.match(c, "^%w$") then
			fail(`unknown escape \\{c}`)
		end
		return codeOf(c)
	end

	local function classAtom(): (number?, Types.Predicate?)
		local c = take()
		if c == "" then
			fail("unterminated character class")
		end
		if c == "[" and peek() == ":" then
			local start = pos
			pos += 1
			local negated = eat("^")
			local name = ""
			while nextIs("^%a$") do
				name ..= take()
			end
			if eat(":]") then
				local f = CharSets.posix[name]
				if not f then
					fail(`unknown POSIX class [:{name}:]`)
				end
				return nil, if negated then CharSets.negate(f :: Types.Predicate) else f
			end
			pos = start
		end
		if c == "\\" then
			local e = take()
			if e == "" then
				fail("trailing backslash")
			end
			if SHORTHAND[e] then
				return nil, SHORTHAND[e]
			end
			if e == "b" then
				return 8, nil
			end
			return charEscape(e), nil
		end
		return codeOf(c), nil
	end

	local function parseClass(): Node
		local negated = eat("^")
		local items: { CharSets.Item } = {}
		local first = true
		while true do
			if peek() == "" then
				fail("unterminated character class")
			end
			if peek() == "]" and not first then
				break
			end
			first = false
			local lo, set = classAtom()
			if set then
				table.insert(items, set)
			elseif peek() == "-" and peek(1) ~= "" and peek(1) ~= "]" then
				pos += 1
				local hi = classAtom()
				if not hi then
					fail("invalid range in character class")
				end
				if (hi :: number) < (lo :: number) then
					fail("character class range out of order")
				end
				table.insert(items, { lo :: number, hi :: number })
			else
				table.insert(items, { lo :: number, lo :: number })
			end
		end
		pos += 1
		return { t = "set", f = CharSets.build(items, negated, flags.i == true) }
	end

	local parseAlternation: () -> Node

	local function readName(closer: string): string
		local name = ""
		while nextIs("^[%w_]$") do
			name ..= take()
		end
		if not string.match(name, "^[%a_]") or not eat(closer) then
			fail("bad group name")
		end
		return name
	end

	local function closeGroup()
		if not eat(")") then
			fail("missing )")
		end
	end

	local function body(): Node
		depth += 1
		if depth > 200 then
			fail("groups nested too deeply")
		end
		local saved = table.clone(flags)
		local node = parseAlternation()
		closeGroup()
		flags = saved
		depth -= 1
		return node
	end

	local function capture(name: string?): Node
		groupCount += 1
		local index = groupCount
		if name then
			if names[name] then
				fail(`duplicate group name {name}`)
			end
			names[name] = index
		end
		return { t = "group", index = index, node = body() }
	end

	local function parseGroup(): Node?
		if not eat("?") then
			return capture(nil)
		end
		if eat(":") then
			return body()
		end
		if eat("=") then
			return { t = "look", ahead = true, neg = false, node = body() }
		end
		if eat("!") then
			return { t = "look", ahead = true, neg = true, node = body() }
		end
		if eat("<=") then
			return { t = "look", ahead = false, neg = false, node = body() }
		end
		if eat("<!") then
			return { t = "look", ahead = false, neg = true, node = body() }
		end
		if eat(">") then
			return { t = "atomic", node = body() }
		end
		if eat("<") or eat("P<") then
			return capture(readName(">"))
		end
		-- inline flags: (?i) (?-i) (?im-s:...)
		local changed = table.clone(flags)
		local on, any = true, false
		while nextIs("^[imsx%-]$") do
			local f = take()
			if f == "-" then
				on = false
			elseif f == "i" then
				changed.i = on
			elseif f == "m" then
				changed.m = on
			elseif f == "s" then
				changed.s = on
			else
				changed.x = on
			end
			any = true
		end
		if not any then
			fail("unsupported group syntax")
		end
		if eat(")") then
			flags = changed -- applies to the rest of the enclosing group
			return nil
		end
		if not eat(":") then
			fail("bad inline flags")
		end
		local outer = flags
		flags = changed
		local node = body()
		flags = outer
		return node
	end

	local function parseEscape(): Node
		local e = take()
		if e == "" then
			fail("trailing backslash")
		end
		if SHORTHAND[e] then
			return { t = "set", f = SHORTHAND[e] }
		end
		if e == "b" or e == "B" or e == "A" or e == "z" or e == "Z" then
			return { t = "assert", kind = e :: Types.AssertKind }
		end
		if string.match(e, "^[1-9]$") then
			local digits: string = e
			while nextIs("^%d$") do
				digits ..= take()
			end
			local node: Types.Backref = { t = "backref", ref = tonumber(digits) :: number, ci = flags.i == true }
			table.insert(backrefs, node)
			return node
		end
		if e == "k" then
			if not eat("<") then
				fail("expected < after \\k")
			end
			local node: Types.Backref = { t = "backref", ref = 0, name = readName(">"), ci = flags.i == true }
			table.insert(backrefs, node)
			return node
		end
		if e == "Q" then
			local items: { Node } = {}
			while peek() ~= "" and not eat("\\E") do
				table.insert(items, literal(codeOf(take())))
			end
			return { t = "seq", items = items, quoted = true }
		end
		return literal(charEscape(e))
	end

	-- Skips text that means nothing: (?#comments) and empty \Q\E always,
	-- plus whitespace and # comments with the x flag
	local function skipExtended()
		while peek() ~= "" do
			if eat("(?#") then
				while peek() ~= "" and peek() ~= ")" do
					pos += 1
				end
				closeGroup()
			elseif eat("\\Q\\E") then
				continue
			elseif flags.x and nextIs("^%s$") then
				pos += 1
			elseif flags.x and peek() == "#" then
				while peek() ~= "" and take() ~= "\n" do
				end
			else
				break
			end
		end
	end

	local function parseAtom(): Node?
		local c = take()
		if c == "." then
			local dotAll = flags.s == true
			return {
				t = "set",
				f = function(code: number)
					return dotAll or code ~= 10
				end,
			}
		elseif c == "^" then
			return { t = "assert", kind = if flags.m then "bol" else "A" }
		elseif c == "$" then
			return { t = "assert", kind = if flags.m then "eol" else "z" }
		elseif c == "[" then
			return parseClass()
		elseif c == "(" then
			return parseGroup()
		elseif c == "\\" then
			return parseEscape()
		elseif c == "*" or c == "+" or c == "?" then
			pos -= 1
			fail("nothing to repeat")
		end
		return literal(codeOf(c))
	end

	-- returns min, max or nil if there is no quantifier here
	local function parseQuantifier(): (number?, number?)
		if eat("*") then
			return 0, math.huge
		end
		if eat("+") then
			return 1, math.huge
		end
		if eat("?") then
			return 0, 1
		end
		if peek() ~= "{" then
			return nil, nil
		end
		local start = pos
		pos += 1
		local function number(): number?
			local d = ""
			while nextIs("^%d$") do
				d ..= take()
			end
			return tonumber(d)
		end
		local min = number()
		local max = min
		if eat(",") then
			local upper = number()
			max = upper or math.huge
			if not min and upper then
				min = 0
			end
		end
		if not min or not max or not eat("}") then
			pos = start -- not a quantifier, so "{" is a literal
			return nil, nil
		end
		if (max :: number) < (min :: number) then
			fail("quantifier range out of order")
		end
		if (min :: number) > MAX_REPEAT or (max ~= math.huge and (max :: number) > MAX_REPEAT) then
			fail("repeat count too large")
		end
		return min, max
	end

	local function parseSequence(): Node
		local items: { Node } = {}
		while true do
			skipExtended()
			local c = peek()
			if c == "" or c == "|" or c == ")" then
				break
			end
			local node = parseAtom()
			if node then
				skipExtended()
				local min, max = parseQuantifier()
				if min then
					if node.t == "assert" or node.t == "look" then
						fail("cannot repeat an assertion")
					end
					local greedy, possessive = true, false
					if eat("?") then
						greedy = false
					elseif eat("+") then
						possessive = true
					end
					-- a quantifier after \Q..\E applies to the last character only
					if node.t == "seq" and node.quoted then
						local last = table.remove(node.items)
						if not last then
							fail("nothing to repeat")
						end
						table.insert(items, node)
						node = last
					end
					local repeated: Node =
						{ t = "repeat", node = node :: Node, min = min, max = max :: number, greedy = greedy }
					node = if possessive then { t = "atomic", node = repeated } :: Node else repeated
					if parseQuantifier() then
						fail("nothing to repeat")
					end
				end
				table.insert(items, node)
			end
		end
		return { t = "seq", items = items }
	end

	function parseAlternation(): Node
		local options: { Node } = { parseSequence() }
		while eat("|") do
			table.insert(options, parseSequence())
		end
		if #options == 1 then
			return options[1]
		end
		return { t = "alt", options = options }
	end

	local tree = parseAlternation()
	if pos <= #chars then
		fail("unmatched )")
	end

	for _, node in backrefs do
		local name = node.name
		if name then
			local index = names[name]
			if not index then
				fail(`unknown group name {name}`)
			end
			node.ref = index
		elseif node.ref > groupCount then
			fail(`reference to missing group {node.ref}`)
		end
	end

	return tree, groupCount, names
end

return table.freeze(Parser)
