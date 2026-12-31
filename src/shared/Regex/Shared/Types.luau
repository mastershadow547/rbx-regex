--!strict
--!native
--!optimize 2
-- Types shared by every module in the library.

export type Predicate = (code: number) -> boolean

export type Flags = {
	i: boolean?,
	m: boolean?,
	s: boolean?,
	x: boolean?,
	u: boolean?,
}

export type AssertKind = "A" | "z" | "Z" | "b" | "B" | "bol" | "eol"

export type Backref = { t: "backref", ref: number, name: string?, ci: boolean }

export type Node =
	{ t: "char", c: number }
	| { t: "set", f: Predicate }
	| { t: "assert", kind: AssertKind }
	| { t: "seq", items: { Node }, quoted: boolean? }
	| { t: "alt", options: { Node } }
	| { t: "group", index: number, node: Node }
	| { t: "atomic", node: Node }
	| { t: "look", ahead: boolean, neg: boolean, node: Node }
	| Backref
	| { t: "repeat", node: Node, min: number, max: number, greedy: boolean }

-- A compiled pattern. `code` holds fixed-size instructions:
--   u8 opcode, u8 flags, u16 unused, u32 x, u32 y, u32 z
export type Program = {
	code: buffer,
	sets: { buffer }, -- 256 bytes each: 1 if that code is in the set
	wide: { Predicate }, -- same sets, for code points above 255
	subs: { Program }, -- bodies of atomic groups and lookarounds
	captures: boolean, -- true if running it can change a capture
	registers: number, -- root program only
	-- search hints, root program only
	anchored: boolean,
	prefix: string?, -- every match starts with this text
	required: string?, -- every match contains this text
	first: buffer?, -- 256 bytes: which codes can start a match
	firstWide: Predicate?,
}

-- Subject text, stored in buffers for fast reads
export type Input = {
	text: string,
	codes: buffer, -- u8 per byte, or u32 per code point in UTF-8 mode
	offsets: buffer?, -- UTF-8 mode: u32 byte position of each code point
	n: number,
}

export type Budget = { steps: number, maxSteps: number }

export type Options = {
	maxSteps: number?, -- instructions allowed per call (default 10,000,000)
	maxSubjectLength: number?, -- bytes (default 1,000,000)
	maxPatternLength: number?, -- bytes (default 1,000)
}

export type Match = {
	value: string,
	start: number, -- byte position, 1-based
	finish: number, -- inclusive
	groups: { [number]: string }, -- unmatched groups are nil
	named: { [string]: string },
	groupCount: number,
}

return {}
