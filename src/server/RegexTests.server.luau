--!nonstrict
local Regex = require("@game/ReplicatedStorage/Regex")

local passed, failed = 0, 0

local function show(v)
	if type(v) ~= "table" then return tostring(v) end
	local parts = {}
	for i, x in v do parts[i] = tostring(x) end
	return "{" .. table.concat(parts, "|") .. "}"
end

local function check(name, got, want)
	if show(got) == show(want) then
		passed += 1
	else
		failed += 1
		warn(`FAIL {name}: expected {show(want)}, got {show(got)}`)
	end
end

local function value(pattern, subject, flags)
	local m = Regex.new(pattern, flags):match(subject)
	return m and m.value
end

-- { pattern, subject, expected match (nil = no match), flags }
local cases = {
	{ "abc", "xxabcxx", "abc" },
	{ "a.c", "a\nc", nil },
	{ "a.c", "a\nc", "a\nc", "s" },
	{ [=[\d+]=], "ab123cd", "123" },
	{ [=[[a-c]+]=], "zzbcazz", "bca" },
	{ [=[[^a-c]+]=], "abcxyz", "xyz" },
	{ [=[[[:upper:][:digit:]]+]=], "abAB12cd", "AB12" },
	{ [=[[]a-]+]=], "x]-a]y", "]-a]" },
	{ "^abc$", "abc", "abc" },
	{ "^b$", "a\nb\nc", nil },
	{ "^b$", "a\nb\nc", "b", "m" },
	{ [=[\bcat\b]=], "concat cat", "cat" },
	{ "cat|dog|bird", "hotdog", "dog" },
	{ "a*", "aaa", "aaa" },
	{ "a*?", "aaa", "" },
	{ "a+?", "aaa", "a" },
	{ "a{2,3}", "aaaaa", "aaa" },
	{ "a{2,3}?", "aaaaa", "aa" },
	{ "a{x}", "a{x}", "a{x}" },
	{ "(ab)+", "ababab", "ababab" },
	{ "(?:a*)*b", "aaab", "aaab" },
	{ "(a|b)*?c", "ababc", "ababc" },
	{ "a++a", "aaaa", nil },
	{ "(?>a*)a", "aaaa", nil },
	{ [=[(\w)\1]=], "hello", "ll" },
	{ [=[(?<q>["']).*?\k<q>]=], [=[say "it's" ok]=], [=["it's"]=] },
	{ [=[\d+(?=px)]=], "10em 20px", "20" },
	{ [=[\d+(?!\d|px)]=], "20px 30em", "30" },
	{ [=[(?<=\$)\d+]=], "cost $45", "45" },
	{ [=[(?<!\$)\b\d+]=], "$45 and 67", "67" },
	{ "(?<=a+b)c", "aaabc", "c" },
	{ "hello", "HeLLo", "HeLLo", "i" },
	{ "(?i)ab(?-i)c", "ABc", "ABc" },
	{ "(?i:ab)c", "ABC", nil },
	{ [=[ \d{3} \s \d{4}  # phone ]=], "555 1234", "555 1234", "x" },
	{ [=[\Qa.b*\E]=], "xa.b*x", "a.b*" },
	{ "^.$", "é", nil },
	{ "^.$", "é", "é", "u" },
	{ "[α-ω]+", "abc λόγος", "λ", "u" },
	{ [=[\x41\u0042\x{43}]=], "ABC", "ABC" },
	{ "", "abc", "" },
}
for i, c in cases do
	local ok, result = pcall(value, c[1], c[2], c[4])
	check(`case {i} /{c[1]}/`, result, c[3])
end

local date = Regex.new([=[(?<year>\d{4})-(?<month>\d\d)-(\d\d)]=])
local m = date:match("on 2026-12-30!")
check("named group", m.named.year, "2026")
check("numbered group", m.groups[3], "30")
check("positions", { m.start, m.finish }, { 4, 13 })
check("find", { date:find("2026-12-30") }, { 1, 10, "2026", "12", "30" })
check("test false", date:test("nope"), false)
check("replace template", date:replace("2026-12-30", "$3/${month}/${year}"), "30/12/2026")
check("replace dollars", Regex.new("a"):replace("a", "$$$&"), "$a")
check("replace function", Regex.new([=[\d+]=]):replace("1 2 3", function(x)
	return tonumber(x.value) * 10
end), "10 20 30")
check("replace limit", Regex.new("a"):replace("aaaa", "b", 2), "bbaa")
check("replace empty", Regex.new("x*"):replace("abc", "-"), "-a-b-c-")
check("split", Regex.new([=[\s*,\s*]=]):split("a , b,c"), { "a", "b", "c" })
check("split chars", Regex.new(""):split("abc"), { "a", "b", "c" })
check("split captures", Regex.new("([+-])"):split("1+2-3"), { "1", "+", "2", "-", "3" })

local words = {}
for match in Regex.new([=[\w+]=]):gmatch("one two three") do
	table.insert(words, match.value)
end
check("gmatch", words, { "one", "two", "three" })

local nasty = "a.b*c?(d) [e] {f} ^$ |\\ - #\n\t"
check("escape", value("^" .. Regex.escape(nasty) .. "$", nasty), nasty)
check("escape x flag", value("^" .. Regex.escape(nasty) .. "$", nasty, "x"), nasty)

check("long input", #value("(?:ab)+", string.rep("ab", 50000)), 100000)
check("long greedy", #value(".*x", string.rep("a", 100000) .. "x"), 100001)

for _, bad in { "(", ")", "[a", "*a", "a**", "[z-a]", [=[\2(a)]=], [=[\k<no>]=], "a{3,2}", "\\", [=[\q]=] } do
	check(`rejects /{bad}/`, (pcall(Regex.new, bad)), false)
end

local evil = Regex.new("^(a+)+$", nil, { maxSteps = 10000 })
local ok, err = pcall(function()
	return evil:test(string.rep("a", 40) .. "!")
end)
check("step limit", not ok and string.find(tostring(err), "step limit") ~= nil, true)

local safe, message = Regex.tryNew("(")
check("tryNew bad", { safe == nil, message ~= nil }, { true, true })
local okMatch, found = evil:tryMatch(string.rep("a", 40) .. "!")
check("tryMatch does not throw", { okMatch, found == nil }, { false, true })
check("subject cap", (pcall(function()
	return Regex.new("a", nil, { maxSubjectLength = 3 }):test("aaaa")
end)), false)
check("pattern cap", (Regex.tryNew(string.rep("a", 1001))), nil)
check("NaN limit", (Regex.tryNew("a", nil, { maxSteps = 0 / 0 })), nil)
check("empty repeat bomb", (Regex.tryNew("(?:(?:(?:){10000}){10000}){10000}")), nil)
check("shared budget", (pcall(function()
	return Regex.new("a", nil, { maxSteps = 100 }):matchAll(string.rep("a", 1000))
end)), false)
check("utf8 init", (Regex.new(".", "u"):match("éa", 2) :: any).value, "a")

print(`Regex tests: {passed} passed, {failed} failed`)
