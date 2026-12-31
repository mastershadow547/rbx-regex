--!strict
-- Numbers shared by the Compiler (writes them) and the Matcher (reads them).
return table.freeze({
	CHAR = 1, -- x = code
	SET = 2, -- x = set index
	SPLIT = 3, -- try x first, then y
	JUMP = 4, -- x = target
	MARK = 5, -- register[x] = position (loop start, or start of a group)
	CLOSE = 6, -- group x ends here
	GREEDY = 7, -- x = min, y = max, z = set index, flags = 1 if possessive
	LAZY = 8, -- x = min, y = max, z = set index
	ASSERT = 9, -- x = assertion kind
	CHECK = 10, -- if register[x] == position, jump to y
	BACKREF = 11, -- x = group, flags = 1 if case-insensitive
	ATOMIC = 12, -- x = sub-program index
	LOOK = 13, -- x = sub-program index, y = longest, z = shortest, flags = 1 ahead + 2 negated
	MATCH = 14,

	-- assertion kinds
	A = 1,
	Z_END = 2, -- \z
	Z_LINE = 3, -- \Z
	BOL = 4,
	EOL = 5,
	WORD = 6, -- \b
	NOT_WORD = 7, -- \B

	SIZE = 16, -- bytes per instruction; jump targets are byte offsets
	INFINITE = 0xFFFFFFFF,
})
