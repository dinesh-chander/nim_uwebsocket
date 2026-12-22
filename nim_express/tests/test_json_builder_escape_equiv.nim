## Equivalence tests for the standalone `json_builder` SWAR escape scan:
## `JsonBuilder.addEscaped` must match a scalar reference implementation
## on clean, special-dense, SWAR-boundary (7/8/15/16/31/32), control-byte,
## and high-byte inputs. Covers the same cases as the response.nim builder
## but against `src/nim_express/json_builder` directly.
import std/[strutils, unittest]

import ../src/nim_express/json_builder

proc refAddEscaped(s: string): string =
  result = "\""
  for c in s:
    case c
    of '"': result.add("\\\"")
    of '\\': result.add("\\\\")
    of '\n': result.add("\\n")
    of '\r': result.add("\\r")
    of '\t': result.add("\\t")
    else:
      if ord(c) < 0x20:
        result.add("\\u00")
        result.add("0123456789abcdef"[(ord(c) shr 4) and 0x0f])
        result.add("0123456789abcdef"[ord(c) and 0x0f])
      else:
        result.add(c)
  result.add("\"")

proc buildEscaped(s: string): string =
  var builder = initJsonBuilder()
  builder.addEscaped(s)
  builder.finish()

suite "json_builder escape equivalence":
  test "addEscaped matches scalar reference":
    let cases = @[
      "", "plain", "\"quoted\"", "back\\slash", "line\nbreak\ttab\rret",
      repeat("safe-string_123 ", 8),                  # 128 clean bytes
      repeat("a", 7) & "\"", repeat("a", 8) & "\"",
      repeat("a", 15) & "\"", repeat("a", 16) & "\"",
      repeat("a", 31) & "\\", repeat("a", 32) & "\n",
      "\"" & repeat("a", 40), repeat("ab\"\\", 16),
      "ctl" & chr(0x01) & chr(0x1f) & chr(0x00) & "end",
      repeat("a", 47) & chr(0x02), repeat("a", 48) & chr(0x1f),
      repeat("x", 7) & chr(0x08), repeat("x", 8) & chr(0x0c),
      "caf\xc3\xa9 raw",                              # high bytes pass through
      repeat("caf\xc3\xa9 ", 20),
    ]
    for c in cases:
      check buildEscaped(c) == refAddEscaped(c)
