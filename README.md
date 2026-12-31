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
- [Changes in this version](#changes-in-this-version)

## Features

- Capture groups (numbered and named) and backreferences
- Lookahead and lookbehind, including variable-length lookbehind
- Greedy, lazy and possessive quantifiers, and atomic groups
- Character classes, shorthand classes and POSIX classes
- UTF-8 mode
- Match, find, iterate, replace, split and escape
- Limits that stop expensive patterns, counted per instruction
- Compiled patterns and matcher state stored in `buffer`s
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
│       │   ├── Compiler.luau  syntax tree -> instruction buffer
│       │   ├── Opcodes.luau   numbers shared by Compiler and Matcher
│       │   └── Matcher.luau   runs the instructions
│       └── Shared/
│           ├── CharSets.luau  character classes
│           └── Types.luau     shared types
└── server/
    └── RegexTests.server.luau
```

1. Run `rojo serve` in the project folder.
2. In Roblox Studio, open the Rojo plugin and click **Connect**.

Without Rojo, create the same ModuleScripts and folders by hand: `init.luau` is the `Regex` ModuleScript, with `Parsing`, `Engine` and `Shared` folders inside it.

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

Compiles a pattern. Raises an error if the pattern or an option is invalid, including a misspelled option name.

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

Faster than `match` when you only need yes or no, because it builds no result strings or tables.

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

Returns the start, end and captures, like `string.find`. For patterns with thousands of groups, use `match` instead (Luau limits how many values a function can return).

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

Returns the new string and the number of replacements. `limit` caps how many are made and must be 0 or more.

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

A function receives each `Match`. Return the new text, or `nil` or `false` to keep the match (as with `string.gsub`).

```lua
print(numbers:replace("5 and 10", function(m)
	return tonumber(m.value) * 2
end))  --> 10 and 20 2
```

#### `re:split(subject, limit?) -> { string }`

Splits at each match. Captured groups are included in the result. `limit` is the maximum number of splits. An empty match right after the previous match is ignored, so `\s*` splits `"a b"` into `a` and `b`.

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
| `(?#text)` | comment; allowed between an item and its quantifier |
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
| `maxSteps` | 10,000,000 | instructions run per call |
| `maxSubjectLength` | 1,000,000 | bytes of text |
| `maxPatternLength` | 1,000 | bytes of pattern |

Fixed limits: repeat counts up to 10,000, groups nested up to 200 deep, a compiled size of 50,000 instructions and a backtrack stack of 1,000,000 entries.

A step is one instruction, or one character consumed by a repeat or backreference. A search for leading or required text does not count, because it is a single fast `string.find`.

A compiled pattern is private to the library, so other code cannot change what a `Regex` object matches.

`gmatch`, `matchAll`, `replace` and `split` share one step budget across all their matches. Very large texts may need a higher `maxSteps`.

Some patterns, such as `^(a+)+$`, take exponential time on certain text. With player input:

- Don't let players write patterns that run on the server.
- Use a low `maxSteps` and `maxSubjectLength`.
- Use `tryMatch`, or wrap calls in `pcall`.
- Use `Regex.escape` when building a pattern from their text.

## Performance

- Compile once and reuse the object. Don't call `Regex.new` inside a loop. Compiling costs more than in the previous version.
- Use `test` or `find` when you don't need a `Match` table.
- Patterns with leading or required literal text are the cheapest to search for.
- Avoid scanning large text every frame.
- Every module has `--!native` and `--!optimize 2`. Native code generation runs on the server, so expect client scripts to be closer to the interpreted column.

### What the library does for you

| Optimization | Example |
|---|---|
| Jumps to the leading literal | `https://\S+` |
| Gives up at once if required text is missing | `\w+#\d` on text with no `#` |
| Skips positions that cannot start a match | `\d+px` |
| Runs one-character repeats in a tight loop | `[a-z]*`, `(?:a\|b)+` |
| Keeps no backtrack point when giving back cannot help | `\d+:`, `a++` |
| Tries only possible start positions in a lookbehind | `(?<=ab)c` |

### Benchmarks

Milliseconds per run with the Luau command-line tool on one Linux machine. These are not Roblox Studio timings; compare the columns, not the absolute numbers.

| Case | Native, before | Native, now | Interpreted, before | Interpreted, now |
|---|---|---|---|---|
| Literal far into the text | 0.264 | 0.017 | 0.483 | 0.017 |
| Required text missing | 33.4 | 0.007 | 69.3 | 0.007 |
| Find all words | 28.3 | 10.7 | 39.5 | 18.4 |
| Find all times | 5.1 | 1.9 | 8.2 | 4.7 |
| Find emails | 30.8 | 4.9 | 56.0 | 16.4 |
| Alternation | 4.3 | 1.7 | 7.7 | 4.9 |
| `key=value` captures | 5.2 | 1.6 | 7.6 | 3.6 |
| Large character class | 0.081 | 0.006 | 0.166 | 0.029 |
| Long group loop | 12.1 | 8.3 | 28.5 | 34.6 |
| Lookbehind | 5.5 | 1.9 | 9.9 | 4.9 |
| Atomic group with captures | 7.3 | 5.4 | 15.4 | 18.9 |
| UTF-8 | 2.9 | 1.9 | 4.6 | 3.4 |
| Ignore case | 3.0 | 1.2 | 5.6 | 3.1 |
| Compile a pattern | 0.009 | 0.043 | 0.013 | 0.074 |

To run the benchmark with the [Luau command-line tool](https://github.com/luau-lang/luau/releases), from the project folder:

```
luau -O2 bench/bench.luau
luau --codegen -O2 bench/bench.luau
```

## How it works

1. **Parser** reads the pattern into a syntax tree and reports syntax errors.
2. **Compiler** turns the tree into a `buffer` of 16-byte instructions, turns character classes into 256-byte lookup tables and records search hints.
3. **Matcher** runs the instructions as a backtracking virtual machine.

These are stored in buffers:

| Data | Layout |
|---|---|
| Instructions | 16 bytes each: opcode, flags and three `u32` operands |
| Character classes | 1 byte per value 0–255 |
| Backtrack stack | 16 bytes per entry, reused between searches |
| Captures and registers | `u32` positions |
| Subject text | bytes, or `u32` code points in UTF-8 mode |

The parser still uses tables, since it runs once per pattern.

## Testing

Press Play in Studio. `RegexTests` should print:

```
Regex tests: 65 passed, 0 failed
```

## Not supported

- Recursion and conditional patterns
- Unicode categories such as `\p{L}`
- Unicode-aware `\d`, `\w`, `\s` or case-insensitivity
- `\G`
- Class intersection and subtraction

## Changes in this version

### Fixed

- The step limit only counted backtracking, so a pattern such as `a(?:\B){10000}z` could run for about 30 seconds without being stopped. Every instruction now counts.
- A backreference inside its own repeated group saw a half-updated capture: `^(a|b\1)+$` wrongly matched `abb`.
- `split` with a pattern that can match nothing returned extra empty strings.
- A `(?#comment)` between an item and its quantifier raised "nothing to repeat".
- A replacement function returning `false` inserted the text `false`.
- A misspelled option was silently ignored, and a non-table `options` or non-number `limit` gave an unclear error.
- Other code could edit a compiled pattern through `re.program`.

### Behavior changes to check

- `re.program` no longer exists.
- `maxSteps` counts differently and its default is now 10,000,000. If you set your own value, you may need to raise it.
- `Regex.new` rejects unknown option names, and `replace` and `split` reject negative or NaN limits.

