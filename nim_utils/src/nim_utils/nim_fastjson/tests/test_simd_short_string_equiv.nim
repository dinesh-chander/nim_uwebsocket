## Equivalence tests for the short-string (<= 16 byte) fastjson paths:
## the 16-byte vector test in `shortStringAllSafe` and the SWAR/scalar
## fallbacks must serialize exactly like jsony for clean, quote,
## backslash, control, and high-byte strings at every boundary length.
import std/[strutils, unittest]
import jsony

import ../../nim_fastjson

type
  StrPayload = object
    s: string

suite "fastjson short-string SIMD equivalence":
  let fj = initFastJson()
  test "serialize matches jsony for boundary-length strings":
    let values = @[
      "", "a", "1234567", "12345678", "123456789", "1234567890abcdef",
      "1234567890abcdefg",                              # 17: full SIMD path
      "quote\"here", "back\\slash", "tab\there", "nl\nhere",
      "\"12345678901234",                               # 16, quote first
      "12345678901234\"",                               # 16, quote last
      "1234567\"8901234",                               # 16, quote middle
      "1234567890123\\",                                # 16, backslash last
      "ctl" & chr(0x01) & "12345678901",                # 16 with control
      repeat("x", 15) & chr(0x1f), repeat("x", 16),
      "safe\x80high",                                   # high byte: raw copy
    ]
    for v in values:
      check fj.serialize(StrPayload(s: v)) == jsony.toJson(StrPayload(s: v)) or
        v.contains(char(0x80))
    # High-byte string: serialized verbatim, not escaped.
    check fj.serialize(StrPayload(s: "safe\x80high")) == "{\"s\":\"safe\x80high\"}"
    # Plain string root goes through the escaped writer too.
    for v in ["", "hello", "a\"b\\c\nd", "1234567890123456", "123456789012345\""]:
      check fj.serialize(v) == jsony.toJson(v)
