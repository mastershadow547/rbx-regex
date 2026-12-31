# Regex for Roblox Luau

A regular expression library written in pure Luau. Luau's built-in string patterns have no alternation, no grouped repetition and no lookarounds. This library adds them.

## Contents

- [Features](#features)
- [Installation](#installation)
- [Quick start](#quick-start)
- [API](#api)
- [Syntax](#syntax)
- [Flags](#flags)
- [Safety and limits](#safety-and-limits)
- [Performance](#performance)
- [How it works](#how-it-works)
- [Testing](#testing)
- [Not supported](#not-supported)

## Features

- Capture groups (numbered and named) and backreferences
- Lookahead and lookbehind, including variable-length lookbehind
- Greedy, lazy and possessive quantifiers, and atomic groups
- Character classes, shorthand classes and POSIX classes
- UTF-8 mode
- Match, find, iterate, replace, split and escape
- Limits that stop expensive patterns
- Typed with `--!strict`

## Installation

The project uses [Rojo](https://rojo.space).

```
src/
├── shared/
│   └── Regex/
│       ├── init.luau          public API
│       ├── Parsing/
│       │   └── Parser.luau    pattern -> syntax tree
│       ├── Engine/
│       │   ├── Compiler.luau  syntax tree -> instructions
│       │   └── Matcher.luau   runs the instructions
│       └── Shared/
│           ├── CharSets.luau  character classes
│           └── Types.luau     shared types
└── server/
    └── RegexTests.server.luau
```

1. Run `rojo serve` in the project folder.
2. In Roblox Studio, open the Rojo plugin and click **Connect**.

`default.project.json` places `Regex` in `ReplicatedStorage` and the tests in `ServerScriptService`.

## Quick start

```lua
local Regex = require("@game/ReplicatedStorage/Regex")

local re = Regex.new([=[(?<hour>\d\d):(?<minute>\d\d)]=])
local m = re:match("meet at 18:30")

if m then
	print(m.value)        --> 18:30
	print(m.named.hour)   --> 18
	print(m.groups[2])    --> 30
	print(m.start, m.finish) --> 9 13
end
```

Write patterns in `[=[ ]=]` strings. In normal quotes you must double every backslash: `"\\d+"`.

## API

The examples below use:

```lua
local numbers = Regex.new([=[\d+]=])
```

### Creating

#### `Regex.new(pattern, flags?, options?) -> Regex`

Compiles a pattern. Raises an error if the pattern or an option is invalid.

```lua
local re = Regex.new("hello", "i", { maxSteps = 100_000 })
```

#### `Regex.tryNew(pattern, flags?, options?) -> (Regex?, string?)`

Like `new`, but returns `nil` and a message instead of raising.

```lua
local re, problem = Regex.tryNew("(")
if not re then
	warn(problem)
end
```

### Matching

`init` is the byte position to start from. It defaults to 1, and negative values count from the end.

#### `re:test(subject, init?) -> boolean`

```lua
print(numbers:test("abc 42"))  --> true
```

#### `re:match(subject, init?) -> Match?`

Returns the first match, or `nil`.

```lua
local m = numbers:match("a1 b22", 3)
print(m and m.value)  --> 22
```

#### `re:tryMatch(subject, init?) -> (boolean, Match?, string?)`

Never raises. Returns `true` and the match (or `nil`), or `false`, `nil` and a message.

```lua
local ok, m, problem = numbers:tryMatch("abc 42")
```

#### `re:find(subject, init?) -> (number?, number?, ...string?)`

Returns the start, end and captures, like `string.find`.

```lua
local start, finish = numbers:find("abc 42")
print(start, finish)  --> 5 6
```

#### `re:gmatch(subject) -> () -> Match?`

Iterates over every match.

```lua
for m in numbers:gmatch("1 and 2") do
	print(m.value)
end
```

#### `re:matchAll(subject) -> { Match }`

```lua
print(#numbers:matchAll("1 2 3"))  --> 3
```

### Changing text

#### `re:replace(subject, replacement, limit?) -> (string, number)`

Returns the new string and the number of replacements. `limit` caps how many are made.

```lua
local swap = Regex.new([=[(\w+) (\w+)]=])
print(swap:replace("hello world", "$2 $1"))  --> world hello 1
```

| In a template | Inserts |
|---|---|
| `$0` or `$&` | the whole match |
| `$1`, `$2` | a numbered group |
| `${name}` | a named group |
| `${1}` | group 1, useful before another digit |
| `$$` | a `$` sign |

A function receives each `Match`. Return the new text, or `nil` to keep the match.

```lua
print(numbers:replace("5 and 10", function(m)
	return tonumber(m.value) * 2
end))  --> 10 and 20 2
```

#### `re:split(subject, limit?) -> { string }`

Splits at each match. Captured groups are included in the result. `limit` is the maximum number of splits.

```lua
local comma = Regex.new([=[\s*,\s*]=])
print(table.concat(comma:split("a , b,c"), "|"))  --> a|b|c
```

#### `Regex.escape(text) -> string`

Makes text safe to put inside a pattern. Use it for player names and other input.

```lua
local re = Regex.new(Regex.escape("1+1=2?"))
print(re:test("is 1+1=2?"))  --> true
```

### The Match object

| Field | Type | Meaning |
|---|---|---|
| `value` | `string` | the matched text |
| `start` | `number` | first byte of the match |
| `finish` | `number` | last byte of the match (inclusive) |
| `groups` | `{ [number]: string }` | numbered captures; unmatched ones are `nil` |
| `named` | `{ [string]: string }` | named captures |
| `groupCount` | `number` | number of groups in the pattern |

### Types

```lua
local re: Regex.Regex = Regex.new("a")
local m: Regex.Match? = re:match("a")
local options: Regex.Options = { maxSteps = 1000 }
local replacement: Regex.Replacement = "$0"
```

## Syntax

### Characters

| Pattern | Matches |
|---|---|
| `abc` | those characters |
| `.` | any character except a newline |
| `\.` `\*` `\(` | the symbol itself |
| `\n` `\r` `\t` `\f` `\v` `\e` `\a` `\0` | control characters |
| `\x41` `\x{41}` `\u0041` `\u{41}` | a character by hex code |
| `\Q...\E` | everything between, taken literally |

### Classes

| Pattern | Matches |
|---|---|
| `[abc]` `[a-z]` | one listed character or range |
| `[^abc]` | one character not listed |
| `\d` `\D` | digit / not a digit |
| `\w` `\W` | letter, digit or `_` / not one |
| `\s` `\S` | whitespace / not whitespace |
| `\h` `\H` | space or tab / neither |

POSIX classes go inside brackets, such as `[[:alpha:]]` or `[[:^digit:]]`: `alnum` `alpha` `ascii` `blank` `cntrl` `digit` `graph` `lower` `print` `punct` `space` `upper` `word` `xdigit`.

### Anchors

| Pattern | Position |
|---|---|
| `^` | start of text (or of a line with `m`) |
| `$` | end of text (or of a line with `m`) |
| `\A` | start of text |
| `\z` | end of text |
| `\Z` | end of text, or before a final newline |
| `\b` `\B` | word boundary / not a word boundary |

Inside a class, `\b` means backspace.

### Quantifiers

| Greedy | Lazy | Possessive | Repeats |
|---|---|---|---|
| `*` | `*?` | `*+` | 0 or more |
| `+` | `+?` | `++` | 1 or more |
| `?` | `??` | `?+` | 0 or 1 |
| `{3}` | `{3}?` | `{3}+` | exactly 3 |
| `{2,}` | `{2,}?` | `{2,}+` | 2 or more |
| `{2,5}` | `{2,5}?` | `{2,5}+` | 2 to 5 |
| `{,5}` | `{,5}?` | `{,5}+` | up to 5 |

Greedy takes as much as it can, lazy as little as it can, and possessive never gives characters back.

### Groups

| Pattern | Meaning |
|---|---|
| `(x)` | capture group |
| `(?:x)` | group without capturing |
| `(?<name>x)` `(?P<name>x)` | named group |
| `a\|b` | either side |
| `\1` `\k<name>` | the same text a group captured |
| `(?=x)` `(?!x)` | followed by / not followed by |
| `(?<=x)` `(?<!x)` | preceded by / not preceded by |
| `(?>x)` | atomic: no backtracking into it |
| `(?#text)` | comment |
| `(?i)` `(?-i)` `(?i:x)` | turn flags on or off (`i`, `m`, `s`, `x`) |

## Flags

Pass flags as a string, such as `Regex.new("abc", "im")`.

| Flag | Effect |
|---|---|
| `i` | ignore case (ASCII letters only) |
| `m` | `^` and `$` match at each line |
| `s` | `.` also matches newlines |
| `x` | ignore spaces in the pattern and allow `#` comments |
| `u` | treat pattern and text as UTF-8 characters instead of bytes |

Without `u`, a character such as `é` counts as two bytes. With `u`, both strings must be valid UTF-8. Positions are always byte positions, so they work with `string.sub`.

## Safety and limits

| Option | Default | Limits |
|---|---|---|
| `maxSteps` | 5,000,000 | matching work per call |
| `maxSubjectLength` | 1,000,000 | bytes of text |
| `maxPatternLength` | 1,000 | bytes of pattern |

Fixed limits: repeat counts up to 10,000, groups nested up to 200 deep, a capped compiled size and a capped backtrack stack.

`gmatch`, `matchAll`, `replace` and `split` share one step budget across all their matches. Very large texts may need a higher `maxSteps`.

Some patterns, such as `^(a+)+$`, take exponential time on certain text. With player input:

- Don't let players write patterns that run on the server.
- Use a low `maxSteps` and `maxSubjectLength`.
- Use `tryMatch`, or wrap calls in `pcall`.
- Use `Regex.escape` when building a pattern from their text.

## Performance

- Compile once and reuse the object. Don't call `Regex.new` inside a loop.
- The matcher skips positions where a match cannot start. Patterns with a definite first character benefit most.
- Avoid scanning large text every frame.
- Every module has `--!native` and `--!optimize 2`.

To benchmark with the [Luau command-line tool](https://github.com/luau-lang/luau/releases):

```
luau bench/bench.luau
luau --codegen bench/bench.luau
```

## How it works

1. **Parser** reads the pattern into a syntax tree and reports syntax errors.
2. **Compiler** turns the tree into a list of instructions.
3. **Matcher** runs them as a backtracking virtual machine with its own stack. It reads the text from a `buffer`.

## Testing

Press Play in Studio. `RegexTests` should print:

```
Regex tests: 79 passed, 0 failed
```

## Not supported

- Recursion and conditional patterns
- Unicode categories such as `\p{L}`
- Unicode-aware `\d`, `\w`, `\s` or case-insensitivity
- `\G`
- Class intersection and subtraction
