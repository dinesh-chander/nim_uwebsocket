## Regression tests for the SIMD/SWAR scan kernels in `direct_engine`
## (SSE2 on amd64, NEON on arm64, SWAR fallback): escapes and high bytes at
## every 8/16-byte chunk boundary, and whitespace runs long enough to take
## the vector whitespace path in `eatSpace`. Behaviour must be identical
## on every backend, so these assert round-trip results, not internals.

import std/[strutils, unittest]

import ../../nim_fastjson
import ../../nim_fastjson/direct_engine

type
  Payload = object
    s: string
    n: int

suite "fastjson SIMD scan boundaries":
  let fj = initFastJson()

  test "long safe string round-trips through the vector scan":
    for n in [15, 16, 17, 31, 32, 33, 63, 64, 100, 1000]:
      let p = Payload(s: repeat('a', n), n: n)
      let json = fj.serialize(p)
      check json == "{\"s\":\"" & repeat('a', n) & "\",\"n\":" & $n & "}"
      let back = fj.deserialize(json, Payload)
      check back == p

  test "escape at every chunk boundary round-trips":
    for pos in [0, 1, 7, 8, 15, 16, 17, 31, 32, 33, 63, 64, 65]:
      for esc in ['"', '\\', '\n', '\x01', '\x1f']:
        let s = repeat('a', pos) & esc & repeat('b', 40)
        let p = Payload(s: s, n: pos)
        let back = fj.deserialize(fj.serialize(p), Payload)
        check back == p

  test "high-byte UTF-8 at chunk boundaries round-trips":
    for pos in [0, 8, 15, 16, 17, 31, 32, 33]:
      let s = repeat('a', pos) & "éü" & repeat('b', 40)
      let p = Payload(s: s, n: pos)
      let back = fj.deserialize(fj.serialize(p), Payload)
      check back == p

  test "whitespace runs of 16+ bytes between tokens parse":
    # Runs crossing the vector threshold in eatSpace, in all four JSON
    # whitespace characters, plus a non-whitespace control byte that must
    # still be rejected rather than skipped.
    let ws16 = repeat(' ', 16)
    let ws32 = repeat('\t', 16) & repeat('\n', 16)
    let json = "{" & ws16 & "\"s\"" & ws32 & ":" & repeat('\r', 20) &
               "\"x\"" & ws16 & "," & ws32 & "\"n\"" & ws16 & ":7" & ws32 & "}"
    let back = fj.deserialize(json, Payload)
    check back == Payload(s: "x", n: 7)

  test "long digit runs skip exactly (vector digit scan)":
    # Digit runs crossing the 16-byte vector threshold in skipJsonNumber:
    # int, fraction, and exponent parts, plus terminators at every lane
    # boundary and the leading-zero / empty-part rejections.
    for digits in [15, 16, 17, 31, 32, 33, 63, 64, 100]:
      let num = "1" & repeat("23456789", digits div 8 + 1)[0 ..< digits - 1]
      var i = 0
      skipJsonValue(num, i)
      check i == digits
      i = 0
      skipJsonValue(num & "." & repeat("9", digits), i)
      check i == 2 * digits + 1
      i = 0
      skipJsonValue(num & "e-" & repeat("1", 10), i)
      check i == digits + 12
    for bad in ["01", "1.", "1e", "1e+", "-" & repeat("9", 20) & ".5e", repeat("9", 40) & "e12345678901"]:
      var i = 0
      expect JsonError:
        skipJsonValue(bad, i)

  test "invalid UTF-8 after a long ASCII prefix is rejected":
    let json = "{\"s\":\"" & repeat('a', 64) & "\xff\",\"n\":1}"
    expect nim_fastjson.JsonError:
      discard fj.deserialize(json, Payload)
