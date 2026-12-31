--!native
--!optimize 2
-- Run from the project folder:  luau --codegen -O2 bench/bench.luau
local Regex = require("../src/shared/Regex")

local function bench(name: string, rounds: number, f: () -> ())
	f() -- warm up
	local start = os.clock()
	for _ = 1, rounds do
		f()
	end
	print(string.format("%-28s %10.3f ms", name, (os.clock() - start) / rounds * 1000))
end

local words = string.rep("the quick brown fox 12:30 jumps@example.com over ", 2000)
local rows = string.rep("key_1=value, ", 2000)

local function all(pattern: string, subject: string, flags: string?)
	local re = Regex.new(pattern, flags)
	return function()
		re:matchAll(subject)
	end
end

local function test(pattern: string, subject: string, flags: string?)
	local re = Regex.new(pattern, flags, { maxSteps = 100_000_000 })
	return function()
		re:test(subject)
	end
end

bench("compile", 2000, function()
	Regex.new([=[(?<user>[\w.]+)@(?<host>\w+)\.(com|org)]=])
end)
bench("literal, far away", 200, test("needle", words .. "needle"))
bench("missing required text", 20, test([[\w+#\d]], words))
bench("find all words", 10, all([[\w+]], words))
bench("find all times", 20, all([[(\d+):(\d+)]], words))
bench("emails", 3, all([=[[\w.]+@\w+\.com]=], words))
bench("alternation", 5, all("fox|dog|cat", words))
bench("key=value captures", 10, all([[(\w+)=(\w+)]], rows))
bench("large class", 20, test("[" .. string.rep("ab", 400) .. "]*!", string.rep("b", 2000) .. "!"))
bench("group loop", 10, test("(?:ab)*c", string.rep("ab", 100000) .. "c"))
bench("lookbehind", 10, all([[(?<=:)\d\d]], words))
bench("atomic with captures", 10, test("(?>(a))*b", string.rep("a", 20000) .. "b"))
bench("unicode", 5, all("é+", string.rep("abcdé ", 3000), "u"))
bench("ignore case", 5, all("QUICK", words, "i"))
