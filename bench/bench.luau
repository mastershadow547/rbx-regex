--!strict
--!native
--!optimize 2
-- Run from the project folder:  luau --codegen bench/bench.luau
local Regex = require("../src/shared/Regex")

local SAMPLES = 5 -- the median of this many samples is reported
local SAMPLE_SECONDS = 0.02

local OPTIONS = { maxSteps = 1e9 }
local text = string.rep("lorem ipsum dolor sit amet 12345 foo@bar.com $99 20px\n", 200)
local unicodeText = string.rep("αβγ λόγος héllo wörld 123 ", 200)
local quoted = string.rep([[say "hello" and 'bye' ]], 200)

-- milliseconds per call
local function measure(work: () -> ()): number
	local function time(count: number): number
		local started = os.clock()
		for _ = 1, count do
			work()
		end
		return os.clock() - started
	end

	local count = 1
	while time(count) < SAMPLE_SECONDS do
		count *= 2
	end

	local results = {}
	for _ = 1, SAMPLES do
		table.insert(results, time(count) * 1000 / count)
	end
	table.sort(results)
	return results[(SAMPLES + 1) // 2]
end

local function report(name: string, work: () -> ())
	print(string.format("  %-28s %10.4f ms", name, measure(work)))
end

local function section(title: string)
	print("\n" .. title)
end

-- finds every match of `pattern` in `subject`
local function all(name: string, pattern: string, subject: string, flags: string?)
	local re = Regex.new(pattern, flags, OPTIONS)
	assert(re:test(subject), name .. ": pattern matches nothing")
	report(name, function()
		re:matchAll(subject)
	end)
end

section("COMPILE")
local function compile(name: string, pattern: string, flags: string?)
	report(name, function()
		Regex.new(pattern, flags)
	end)
end
compile("literal", "hello world")
compile("character classes", "[a-z0-9_][^\\s,;][[:upper:]]")
compile("groups and alternation", "(?<a>cat|dog)(?:s|es)?(\\d+)\\1\\k<a>")
compile("lookarounds", "(?<=a)(?<!b)c(?=d)(?!e)")
compile("large repeat", "(?:ab|cd){100}")
compile("unicode", "[α-ω]+\\s[Α-Ω]+", "u")

section("LITERALS AND CLASSES")
all("literal", "ipsum", text)
all("dot", "d.l.r", text)
all("digits \\d+", "\\d+", text)
all("word \\w+", "\\w+", text)
all("space \\s+", "\\s+", text)
all("negated \\D+ \\W+ \\S+", "\\D\\W\\S", text)
all("class [a-f]+", "[a-f]+", text)
all("negated class", "[^aeiou\\s]+", text)
all("POSIX class", "[[:digit:][:punct:]]+", text)
all("hex escapes", "\\x66\\x6F\\x6F", text)
all("quoted \\Q..\\E", "\\Qfoo@bar.com\\E", text)

section("ANCHORS")
all("start ^", "^lorem", text)
all("end $", "20px\\n$", text)
all("\\A and \\z", "\\Alorem[\\s\\S]*\\z", text)
all("\\Z", "20px\\Z", text)
all("word boundary \\b", "\\bsit\\b", text)
all("non boundary \\B", "\\Bor\\B", text)

section("QUANTIFIERS")
all("greedy *", "l.*m", text)
all("greedy +", "o+", text)
all("optional ?", "dolou?r", text)
all("range {2,4}", "\\d{2,4}", text)
all("lazy *?", "l.*?m", text)
all("lazy +?", "\\d+?", text)
all("possessive ++", "\\d++px", text)
all("atomic (?>)", "(?>\\d+)px", text)
all("repeated group", "(?:\\w+\\s)+\\d+", text)
all("lazy group", "(?:\\w+\\s)+?amet", text)

section("GROUPS")
all("alternation", "lorem|dolor|amet", text)
all("capture groups", "(\\w+)@(\\w+)\\.(\\w+)", text)
all("named groups", "(?<user>\\w+)@(?<host>\\w+)", text)
all("backreference", "(\\w)\\1", text)
all("named backreference", [=[(?<q>["']).*?\k<q>]=], quoted)

section("LOOKAROUNDS")
all("lookahead (?=)", "\\d+(?=px)", text)
all("negative lookahead (?!)", "\\d+(?!px)", text)
all("lookbehind (?<=)", "(?<=\\$)\\d+", text)
all("negative lookbehind (?<!)", "(?<!\\$)\\b\\d+", text)

section("FLAGS")
all("i ignore case", "LOREM", text, "i")
all("m multiline", "^lorem", text, "m")
all("s dot matches newline", "px.lorem", text, "s")
all("x extended", " \\d+ px  # digits then px ", text, "x")
all("inline (?i)", "(?i)IPSUM", text)
all("u unicode literal", "λόγος", unicodeText, "u")
all("u unicode range", "[α-ω]+", unicodeText, "u")
all("u dot", "w.rld", unicodeText, "u")

section("METHODS")
local re = Regex.new("(\\d+)px", nil, OPTIONS)
local spaces = Regex.new("\\s+", nil, OPTIONS)
report("new", function()
	Regex.new("(\\d+)px")
end)
report("tryNew (valid)", function()
	Regex.tryNew("(\\d+)px")
end)
report("tryNew (invalid)", function()
	Regex.tryNew("(")
end)
report("test", function()
	re:test(text)
end)
report("match", function()
	re:match(text)
end)
report("match with init", function()
	re:match(text, #text // 2)
end)
report("tryMatch", function()
	re:tryMatch(text)
end)
report("find", function()
	re:find(text)
end)
report("gmatch", function()
	for _ in re:gmatch(text) do
	end
end)
report("matchAll", function()
	re:matchAll(text)
end)
report("replace (template)", function()
	re:replace(text, "$1em")
end)
report("replace (function)", function()
	re:replace(text, function(m)
		return m.groups[1]
	end)
end)
report("replace (limit 1)", function()
	re:replace(text, "x", 1)
end)
report("split", function()
	spaces:split(text)
end)
report("escape", function()
	Regex.escape(text)
end)

section("WORST CASES")
report("scan, no match", function()
	Regex.new("zzz|qqq", nil, OPTIONS):test(text)
end)
local long = string.rep("a", 100_000) .. "x"
local greedy = Regex.new(".*x", nil, OPTIONS)
report("100k greedy", function()
	greedy:test(long)
end)
local evil = Regex.new("^(a+)+$", nil, { maxSteps = 10_000 })
local bad = string.rep("a", 40) .. "!"
report("step limit (10,000)", function()
	evil:tryMatch(bad)
end)
