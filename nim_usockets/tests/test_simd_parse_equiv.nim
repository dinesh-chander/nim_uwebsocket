## Equivalence tests for the SIMD header-scan kernels in http.nim:
## `findHeaderTerminator` / `findCrlfBounded` / `swarFindByte` (SSE2,
## runtime-dispatched AVX2, NEON) and `hasValidHeaderValueBytes`
## (SSE2/NEON range check) must return exactly the scalar results on
## short, boundary, and long (>32 byte) spans.
import std/[unittest, strutils]

include ../src/nim_usockets/http

proc toBytes(payload: string): seq[byte] =
  result = newSeq[byte](payload.len)
  for i in 0..<payload.len:
    result[i] = byte(payload[i])

proc refFindByte(data: seq[byte], startPos, endPos: int, needle: byte): int =
  var i = startPos
  while i < endPos:
    if data[i] == needle: return i
    inc i
  -1

proc refFindCrlf(data: seq[byte], startPos, endPos: int): int =
  var n = endPos
  if n > data.len: n = data.len
  n -= 1
  var i = startPos
  while i < n:
    if data[i] == byte('\r') and data[i + 1] == byte('\n'): return i
    inc i
  -1

proc refFindHeaderTerminator(data: seq[byte], startPos, endPos: int): int =
  var n = endPos
  if n > data.len: n = data.len
  n -= 3
  if n <= startPos: return -1
  var i = startPos
  while i < n:
    if data[i] == byte('\r') and data[i + 1] == byte('\n') and
       data[i + 2] == byte('\r') and data[i + 3] == byte('\n'): return i
    inc i
  -1

proc refValidHeaderValue(data: seq[byte], startPos, endPos: int): bool =
  var i = startPos
  while i < endPos:
    if not ValidHeaderValueByteTable[data[i]]: return false
    inc i
  true

## Reference: the pre-SIMD SWAR `equalsAsciiNoCase` body (8/4-byte
## `or 0x20` chunks + `ToLowerTable` tail), kept verbatim so the vectorised
## lane path can be checked for exact equivalence on the header-name corpus.
proc refEqualsAsciiNoCase(data: openArray[byte], startPos, endPos: int, literal: string): bool =
  let n = endPos - startPos
  if n != literal.len: return false
  if n <= 0: return true
  var i = 0
  let dataBase = cast[uint](unsafeAddr data[startPos])
  let literalBase = cast[uint](unsafeAddr literal[0])
  while i + 8 <= n:
    var dataWord: uint64
    var literalWord: uint64
    copyMem(addr dataWord, cast[pointer](dataBase + uint(i)), 8)
    copyMem(addr literalWord, cast[pointer](literalBase + uint(i)), 8)
    if (dataWord or AsciiLowerMask64) != literalWord: return false
    i += 8
  if i + 4 <= n:
    var dataWord: uint32
    var literalWord: uint32
    copyMem(addr dataWord, cast[pointer](dataBase + uint(i)), 4)
    copyMem(addr literalWord, cast[pointer](literalBase + uint(i)), 4)
    if (dataWord or AsciiLowerMask32) != literalWord: return false
    i += 4
  while i < n:
    if char(ToLowerTable[data[startPos + i]]) != literal[i]: return false
    inc i
  true

suite "SIMD header-scan equivalence":
  test "findHeaderTerminator matches scalar on varied spans":
    let cases = @[
      "", "\r\n\r\n", "a\r\n\r\n", "\r\n\r\nrest", "no terminator here",
      repeat("x", 40) & "\r\n\r\n",
      repeat("ab\r\n", 20) & "\r\n",          # lone CRLFs, terminator at end
      repeat("x", 33) & "\r\r\n\r\n",          # first \r is a decoy
      repeat("x", 31) & "\r\n\r\n" & repeat("y", 40),
      repeat("x", 63) & "\r\n\r\n",
      repeat("x", 64) & "\r\n\r\n",
      repeat("x", 100) & "\r\n\r\n",
      repeat("\r\n", 30),
    ]
    for c in cases:
      let data = toBytes(c)
      for start in [0, 1, 3]:
        if start <= data.len:
          check findHeaderTerminator(data, start, data.len) ==
            refFindHeaderTerminator(data, start, data.len)
          check findHeaderTerminator(data, start, data.len + 5) ==
            refFindHeaderTerminator(data, start, data.len + 5)

  test "findCrlfBounded matches scalar on varied spans":
    let cases = @[
      "", "a", "\r\n", "ab\r\ncd", repeat("x", 40) & "\r\n",
      repeat("x", 15) & "\r\n", repeat("x", 16) & "\r\n",
      repeat("x", 31) & "\r\n", repeat("x", 32) & "\r\n",
      repeat("x", 47) & "\r\n", repeat("x", 48) & "\r\n",
      repeat("\r", 40) & "\n", repeat("a\r", 20) & "\n",
      repeat("x", 100) & "\r\nrest",
    ]
    for c in cases:
      let data = toBytes(c)
      check findCrlfBounded(data, 0, data.len) == refFindCrlf(data, 0, data.len)
      if data.len >= 3:
        check findCrlfBounded(data, 2, data.len) == refFindCrlf(data, 2, data.len)
        check findCrlfBounded(data, 0, data.len - 1) == refFindCrlf(data, 0, data.len - 1)

  test "swarFindByte matches scalar, including past 16 and 32 bytes":
    let data = toBytes(repeat("abcdefgh", 16) & "needle" & repeat("z", 40))
    for needle in [byte('a'), byte('n'), byte('z'), byte('q'), byte('\r')]:
      for start in [0, 1, 15, 16, 17, 31, 32, 33, 100]:
        if start <= data.len:
          check swarFindByte(data, start, data.len, needle) ==
            refFindByte(data, start, data.len, needle)
    let short = toBytes("short")
    check swarFindByte(short, 0, short.len, byte('o')) == 2
    check swarFindByte(short, 0, short.len, byte('x')) == -1

  test "equalsAsciiNoCase matches pre-SIMD SWAR on header-name corpus":
    let literals = @["host", "cookie", "expect", "upgrade", "connection",
      "content-type", "content-length", "sec-websocket-key",
      "sec-websocket-version", "sec-websocket-extensions", "chunked",
      "keep-alive", "100-continue", "close", "x-custom-header-name",
      "aaaaaaaaaaaaaaaa", "aaaaaaaaaaaaaaaaa", "0123456789abcdef"]
    # Variants: exact, upper, mixed, one-byte off at each lane boundary,
    # wrong length, and offset windows inside a padded buffer.
    for lit in literals:
      for variant in [lit, lit.toUpperAscii(), lit.toUpperAscii()[0..<lit.len div 2] & lit[lit.len div 2..^1]]:
        let data = toBytes(variant)
        check equalsAsciiNoCase(data, 0, data.len, lit) ==
          refEqualsAsciiNoCase(data, 0, data.len, lit)
        check equalsAsciiNoCase(data, 0, data.len, lit) == true
      for pos in [0, 7, 8, 15, 16, 17, 31, 32]:
        if pos < lit.len:
          var bad = lit
          bad[pos] = if bad[pos] == 'a': 'b' else: 'a'
          let data = toBytes(bad)
          check equalsAsciiNoCase(data, 0, data.len, lit) == false
          check equalsAsciiNoCase(data, 0, data.len, lit) ==
            refEqualsAsciiNoCase(data, 0, data.len, lit)
      let padded = toBytes("XX" & lit & "YY")
      check equalsAsciiNoCase(padded, 2, 2 + lit.len, lit) ==
        refEqualsAsciiNoCase(padded, 2, 2 + lit.len, lit)
      check equalsAsciiNoCase(padded, 2, 2 + lit.len - 1, lit) == false

  test "equalsAsciiNoCase AVX2 lane path matches SWAR for n >= 32":
    # `nocase_avx2_lanes` runs only at n >= 32 and hands the remainder
    # to the SSE2 lane loop; exercise 32/33/48/64-byte literals, a
    # mismatch at every position (including the second 32-byte lane
    # and the AVX2->SSE2 handoff tail), and offset windows.
    let longLiterals = @[
      "abcdefghijklmnopqrstuvwxyz012345",        # 32
      "abcdefghijklmnopqrstuvwxyz0123456",      # 33
      "abcdefghijklmnopqrstuvwxyz0123456789abcdefghijkl", # 48
      "abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz01", # 64
      "abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz012", # 65
    ]
    for lit in longLiterals:
      check lit.len >= 32
      for variant in [lit, lit.toUpperAscii(),
          lit.toUpperAscii()[0..<lit.len div 2] & lit[lit.len div 2..^1]]:
        let data = toBytes(variant)
        check equalsAsciiNoCase(data, 0, data.len, lit) == true
        check equalsAsciiNoCase(data, 0, data.len, lit) ==
          refEqualsAsciiNoCase(data, 0, data.len, lit)
      for pos in 0 ..< lit.len:
        var bad = lit.toUpperAscii()
        bad[pos] = if bad[pos] == 'A': 'B' else: 'A'
        let data = toBytes(bad)
        check equalsAsciiNoCase(data, 0, data.len, lit) == false
        check equalsAsciiNoCase(data, 0, data.len, lit) ==
          refEqualsAsciiNoCase(data, 0, data.len, lit)
      for offset in [0, 1, 2, 5, 31, 32]:
        let padded = toBytes(repeat('X', offset) & lit.toUpperAscii() & "YY")
        check equalsAsciiNoCase(padded, offset, offset + lit.len, lit) == true
        check equalsAsciiNoCase(padded, offset, offset + lit.len, lit) ==
          refEqualsAsciiNoCase(padded, offset, offset + lit.len, lit)
        if lit.len > 32 and lit[32] != 'z':
          var badPadded = padded
          badPadded[offset + 32] = byte('Z')  # mismatch in the second AVX2 lane / handoff
          check equalsAsciiNoCase(badPadded, offset, offset + lit.len, lit) == false

  test "hasValidHeaderValueBytes matches table predicate":
    let good = repeat("User-Agent: Mozilla/5.0 (X11; Linux x86_64) ", 4)
    let data = toBytes(good & "\t\x80\xff ~!@#")
    check hasValidHeaderValueBytes(data, 0, data.len) == true
    check hasValidHeaderValueBytes(data, 0, data.len) ==
      refValidHeaderValue(data, 0, data.len)
    # Invalid byte at every lane position of a 32+ byte span.
    for pos in [0, 1, 7, 8, 15, 16, 17, 31, 32, 33, 47, 48]:
      var bad = repeat("a", 49)
      bad[pos] = chr(0x01)
      let bdata = toBytes(bad)
      check hasValidHeaderValueBytes(bdata, 0, bdata.len) == false
      check hasValidHeaderValueBytes(bdata, 0, bdata.len) ==
        refValidHeaderValue(bdata, 0, bdata.len)
    for badByte in [0x00, 0x08, 0x0A, 0x0D, 0x1F, 0x7F]:
      let bdata = toBytes(repeat("ok ", 10) & chr(badByte) & repeat("ok ", 10))
      check hasValidHeaderValueBytes(bdata, 0, bdata.len) == false
    for okByte in [0x09, 0x20, 0x7E, 0x80, 0xFF]:
      let odata = toBytes(repeat("ok ", 10) & chr(okByte) & repeat("ok ", 10))
      check hasValidHeaderValueBytes(odata, 0, odata.len) == true
    check hasValidHeaderValueBytes(data, 0, 0) == true
    check hasValidHeaderValueBytes(data, 5, 5) == true
    check hasValidHeaderValueBytes(data, 10, data.len - 1) ==
      refValidHeaderValue(data, 10, data.len - 1)
