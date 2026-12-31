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

export type Opcode =
	"char"
	| "set"
	| "split"
	| "jump"
	| "save"
	| "greedy"
	| "lazy"
	| "assert"
	| "mark"
	| "check"
	| "backref"
	| "atomic"
	| "look"
	| "match"

export type Instruction = {
	op: Opcode,
	x: number, -- char code, slot, register, jump target, group or minimum
	y: number, -- second jump target or maximum
	f: Predicate?,
	kind: AssertKind?,
	sub: { Instruction }?, -- body of an atomic group or lookaround
	flag: boolean, -- lookahead, or case-insensitive backreference
	neg: boolean,
}

export type Program = { Instruction }

-- Subject text, stored in buffers for fast reads
export type Input = {
	text: string,
	codes: buffer, -- u8 per byte, or u32 per code point in UTF-8 mode
	offsets: buffer?, -- UTF-8 mode: u32 byte position of each code point
	n: number,
}

export type Budget = { steps: number, maxSteps: number }

export type Options = {
	maxSteps: number?, -- work allowed per call (default 5,000,000)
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

return nil
