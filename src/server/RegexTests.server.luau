local Regex = require("../shared/Regex/init.luau")

local passed, failed = 0, 0

local function check(name: string, got: any, want: any)
	if got == want then
		passed += 1
	else
		failed += 1
		warn(`FAIL {name}: expected {want}, got {got}`)
	end
end

local function value(pattern: string, subject: string, flags: string?): string?
	local m = Regex.new(pattern, flags):match(subject)
	return if m then m.value else nil
end

local function errors(name: string, text: string, f: () -> ...any)
	local ok, problem = pcall(f)
	check(name, not ok and string.find(tostring(problem), text, 1, true) ~= nil, true)
end

-- basics
check("literal", value("abc", "xxabcxx"), "abc")
check("no match", value("abd", "xxabcxx"), nil)
check("dot", value("a.c", "a\nc abc"), "abc")
check("dotall", value("a.c", "a\nc", "s"), "a\nc")
check("class", value("[a-c]+", "zzcabz"), "cab")
check("negated class", value("[^a-c]+", "abzzc"), "zz")
check("posix", value("[[:digit:]]+", "ab12"), "12")
check("alternation", value("cat|dog", "hotdog"), "dog")
check("single char alternation", value("(?:a|b)+c", "xxababc"), "ababc")
check("ignore case", value("hello", "HeLLo", "i"), "HeLLo")
check("multiline", value("^b$", "a\nb\nc", "m"), "b")
check("extended", value("a b  # comment", "ab", "x"), "ab")
check("comment before quantifier", value("a(?#note)+", "aaa"), "aaa")
check("quoted", value([[\Qa.b\E+]], "a.bbb"), "a.bbb")

-- quantifiers
check("greedy", value("<.+>", "<a><b>"), "<a><b>")
check("lazy", value("<.+?>", "<a><b>"), "<a>")
check("possessive", value("a++a", "aaaa"), nil)
check("possessive optional", value("a?+a", "a"), nil)
check("atomic", value("(?>a+)b", "aaab"), "aaab")
check("atomic no giving back", value("(?>a|ab)c", "abc"), nil)
check("counted", value("a{2,3}", "aaaaa"), "aaa")
check("literal brace", value("a{,}", "a{,}"), "a{,}")
check("empty loop ends", value("(a*)*b", "aab"), "aab")
check("auto possessive keeps result", value([[\d+:\d+]], "t 12:30"), "12:30")

-- groups
local m = Regex.new([=[(?<key>\w+)=(\w*)]=]):match("  name=bob")
assert(m)
check("named", m.named.key, "name")
check("numbered", m.groups[2], "bob")
check("start", m.start, 3)
check("finish", m.finish, 10)
check("backreference", value([[(\w)\1]], "abccd"), "cc")
check("backreference ignore case", value([[(a)\1]], "aA", "i"), "aA")
check("backreference in own loop", value([[^(a|b\1)+$]], "aba"), "aba")
check("backreference in own loop fails", value([[^(a|b\1)+$]], "abb"), nil)

-- anchors and lookarounds
check("lookahead", value("a(?=b)", "acab"), "a")
check("negative lookahead", value("a(?!c)", "acab"), "a")
check("lookbehind", value([[(?<=\$)\d+]], "cost $45"), "45")
check("negative lookbehind", value([[(?<!\$)\b\d+]], "$45 and 7"), "7")
check("variable lookbehind", value("(?<=ab|c)d", "xxcd"), "d")
check("unbounded lookbehind", value("(?<=a+)b", "aaab"), "b")
check("word boundary", value([[\bcat\b]], "concat cat"), "cat")

-- unicode
check("unicode repeat", value("é+", "aééé", "u"), "ééé")
local u = Regex.new("€(.)", "u"):match("é€ü")
assert(u)
check("unicode start", u.start, 3)
check("unicode group", u.groups[1], "ü")

-- API
local numbers = Regex.new([[\d+]])
check("test", numbers:test("abc 42"), true)
check("find", select(2, numbers:find("abc 42")), 6)
check("init", numbers:match("a1 b22", 3).value, "22")
check("negative init", numbers:match("1 2 3", -1).value, "3")
check("init past end", numbers:match("1", 10), nil)
check("matchAll", #numbers:matchAll("1 2 3"), 3)
check("swap", (Regex.new([[(\w+) (\w+)]]):replace("hello world", "$2 $1")), "world hello")
check("template", (Regex.new("(a)"):replace("a", "$0$&$$${1}$9")), "aa$a$9")
check("limit", (numbers:replace("1 2 3", "x", 2)), "x x 3")
check("false keeps match", (numbers:replace("12", function()
	return false
end)), "12")
check("split", table.concat(Regex.new([[\s*,\s*]]):split("a , b,c"), "|"), "a|b|c")
check("split empty matches", table.concat(Regex.new([[\s*]]):split("a b"), "|"), "a|b")
local tricky = "a b.c-d#e\n{1,2}$^|\\[]()*+?"
check("escape", value(Regex.escape(tricky), tricky), tricky)
check("escape extended", value(Regex.escape(tricky), tricky, "x"), tricky)

-- errors and limits
errors("unclosed group", "missing )", function()
	return Regex.new("(")
end)
errors("bad flag", "unknown flag", function()
	return Regex.new("a", "q")
end)
errors("bad option", "unknown option", function()
	return Regex.new("a", nil, { maxStep = 5 } :: any)
end)
errors("bad limit", "limit must be", function()
	return numbers:replace("1", "x", 0 / 0)
end)
errors("bad utf8", "not valid UTF-8", function()
	return Regex.new("a", "u"):test("\255")
end)
errors("too large", "too large", function()
	return Regex.new("(?:(?:ab){10000}){10000}")
end)
errors("catastrophic", "step limit", function()
	return Regex.new("^(a|a?)+$"):test(string.rep("a", 60) .. "!")
end)
errors("zero width work is counted", "step limit", function()
	return Regex.new([[a(?:\B){10000}z]]):test(string.rep("a", 20000) .. "z")
end)
check("long input", Regex.new("(?:ab)*c"):test(string.rep("ab", 200000) .. "c"), true)

print(`Regex tests: {passed} passed, {failed} failed`)
