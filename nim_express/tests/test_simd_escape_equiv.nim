## Equivalence tests for the SIMD escape scans in response.nim:
## `escapeHtml` / `escapeHtmlTo` / `needsHtmlEscape` and
## `JsonBuilder.addEscaped` must match scalar reference implementations
## on clean, special-dense, boundary (15/16/31/32), and high-byte inputs.
import std/[strutils, unittest]

include ../src/nim_express/response

proc refEscapeHtml(value: string): string =
  result = ""
  for c in value:
    case c
    of '&': result.add("&amp;")
    of '<': result.add("&lt;")
    of '>': result.add("&gt;")
    of '"': result.add("&quot;")
    of '\'': result.add("&#39;")
    else: result.add(c)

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

suite "SIMD escape equivalence":
  test "escapeHtml matches scalar reference":
    let cases = @[
      "", "plain text", "&", "<a href=\"x\">'y'</a>", "a & b < c > d",
      repeat("safe text ", 10),                       # 100 clean bytes
      repeat("x", 15) & "&", repeat("x", 16) & "&",
      repeat("x", 31) & "<", repeat("x", 32) & ">",
      "&" & repeat("x", 40), repeat("&<>\"'", 16),
      repeat("x", 47) & "'", repeat("x", 48) & "\"",
      "caf\xc3\xa9 & <tag>",                          # high bytes pass through
    ]
    for c in cases:
      check escapeHtml(c) == refEscapeHtml(c)
      check needsHtmlEscape(c) == (refEscapeHtml(c) != c or c.len == 0 and false)
      var buf = "prefix:"
      escapeHtmlTo(buf, c)
      check buf == "prefix:" & refEscapeHtml(c)
      check escapeHtmlFragment(c) == refEscapeHtml(c)

  test "JsonBuilder.addEscaped matches scalar reference":
    let cases = @[
      "", "plain", "\"quoted\"", "back\\slash", "line\nbreak\ttab\rret",
      repeat("safe-string_123 ", 8),                  # 128 clean bytes
      repeat("a", 15) & "\"", repeat("a", 16) & "\"",
      repeat("a", 31) & "\\", repeat("a", 32) & "\n",
      "\"" & repeat("a", 40), repeat("ab\"\\", 16),
      "ctl" & chr(0x01) & chr(0x1f) & chr(0x00) & "end",
      repeat("a", 47) & chr(0x02), repeat("a", 48) & chr(0x1f),
      "caf\xc3\xa9 raw",                              # high bytes pass through
    ]
    for c in cases:
      check buildEscaped(c) == refAddEscaped(c)
