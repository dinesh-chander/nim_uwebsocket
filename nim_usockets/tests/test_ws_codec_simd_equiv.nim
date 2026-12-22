## Equivalence tests for the SIMD paths in `websocket.nim`:
## case-folded token matching for tokens >= 16 bytes (both overloads)
## and the ASCII pre-scan in `isValidClosePayload`, against scalar
## references. Requires `-d:nimUwebsocketsTest` (test hooks).

import std/[strutils, unicode]
import nim_utils/helpers/fast_map
import ../src/nim_usockets/websocket

proc refContainsToken(value, token: string): bool =
  if value.len == 0 or token.len == 0:
    return false
  var i = 0
  while i < value.len:
    while i < value.len and (value[i] == ' ' or value[i] == '\t' or value[i] == ','):
      inc i
    if i >= value.len:
      break
    let start = i
    while i < value.len and value[i] != ',':
      inc i
    var last = i - 1
    while last >= start and (value[last] == ' ' or value[last] == '\t'):
      dec last
    if last >= start and last - start + 1 == token.len:
      var ok = true
      for j in 0 ..< token.len:
        var c = value[start + j]
        if c in 'A'..'Z':
          c = chr(ord(c) + 32)
        if c != token[j]:
          ok = false
          break
      if ok:
        return true
  false

proc refIsValidClosePayload(payload: string): bool =
  if payload.len == 0:
    return true
  if payload.len == 1 or payload.len > 125:
    return false
  let code = (ord(payload[0]) shl 8) or ord(payload[1])
  let codeOk = (code >= 1000 and code <= 1015 and code != 1004 and code != 1005 and
                code != 1006) or (code >= 3000 and code <= 4999)
  if not codeOk:
    return false
  payload.len == 2 or payload[2 .. ^1].validateUtf8() == -1

var passed = 0
var failed = 0

template check(cond: bool, msg: string) =
  if cond:
    passed += 1
  else:
    failed += 1
    echo "FAIL: ", msg

proc testLongTokens() =
  let tokens = [
    "sec-websocket-extensions",
    "abcdefghijklmnopqrstuvwxyz",
    "abcdefghijklmnop",       # exactly 16
    "abcdefghijklmnopq",      # 17
    "0123456789abcdef0123456789abcdef", # 32
    "0123456789abcdef0123456789abcdefg", # 33
  ]
  for token in tokens:
    check containsHeaderTokenNoCaseForTest(token, token), "exact token " & token
    check containsHeaderTokenNoCaseForTest(token.toUpperAscii(), token),
      "upper value " & token
    check containsHeaderTokenNoCaseForTest("keep-alive, " & token.toUpperAscii() & ", other", token),
      "upper among others " & token
    check containsHeaderTokenNoCaseForTest("\t" & token & "\t, x", token),
      "tab padded " & token
    check containsHeaderTokenNoCaseForTest("other, " & token, token),
      "second token " & token
    check not containsHeaderTokenNoCaseForTest("other", token), "absent " & token
    check not containsHeaderTokenNoCaseForTest(token & "x", token), "longer value " & token
    check not containsHeaderTokenNoCaseForTest(token[0 ..< token.len - 1], token),
      "shorter value " & token
    for pos in 0 ..< token.len:
      var bad = token
      bad[pos] = if token[pos] == 'z': 'y' else: 'z'
      check not containsHeaderTokenNoCaseForTest(bad, token),
        "mismatch at " & $pos & " of " & token
    check containsHeaderTokenNoCaseViewForTest(toFastStringView(token.toUpperAscii()), token),
      "view upper " & token
    check not containsHeaderTokenNoCaseViewForTest(toFastStringView("other"), token),
      "view absent " & token

proc testPunctuationFold() =
  # '@' (0x40) must not fold to '`' (0x60), '[' (0x5B) not to '{'.
  let token = "abc@defghijklmnop"
  check containsHeaderTokenNoCaseForTest(token, token), "at-sign token exact"
  check not containsHeaderTokenNoCaseForTest("abc`defghijklmnop", token),
    "backtick is not at-sign"
  check containsHeaderTokenNoCaseForTest("ABC@DEFGHIJKLMNOP", token), "upper with at-sign"
  let token2 = "abc[defghijklmnop"
  check containsHeaderTokenNoCaseForTest(token2, token2), "bracket token exact"
  check not containsHeaderTokenNoCaseForTest("abc{defghijklmnop", token2),
    "brace is not bracket"

proc testShortTokens() =
  check containsHeaderTokenNoCaseForTest("keep-alive, Upgrade", "upgrade"), "scalar upgrade"
  check containsHeaderTokenNoCaseForTest("UPGRADE", "upgrade"), "scalar upper"
  check not containsHeaderTokenNoCaseForTest("keep-alive", "upgrade"), "scalar absent"
  check containsHeaderTokenNoCaseViewForTest(toFastStringView("Close"), "close"), "view scalar"

proc testClosePayload() =
  proc payload(code: int, reason: string): string =
    result = newString(2 + reason.len)
    result[0] = char((code shr 8) and 0xFF)
    result[1] = char(code and 0xFF)
    if reason.len > 0:
      copyMem(addr result[2], unsafeAddr reason[0], reason.len)
  check isValidClosePayloadForTest(""), "empty payload"
  check isValidClosePayloadForTest(payload(1000, "")), "code only"
  check not isValidClosePayloadForTest(payload(1006, "")), "reserved code 1006"
  check not isValidClosePayloadForTest(payload(999, "")), "code 999"
  for n in [1, 2, 15, 16, 17, 31, 32, 33, 63, 64, 65, 100, 123]:
    let ascii = repeat('a', n)
    check isValidClosePayloadForTest(payload(1000, ascii)) == refIsValidClosePayload(payload(1000, ascii)),
      "ascii reason n=" & $n
    let useLen = min(n, 123)
    let r2 = repeat("é", useLen div 2)
    check isValidClosePayloadForTest(payload(1000, r2)) == refIsValidClosePayload(payload(1000, r2)),
      "utf8 reason n=" & $n
    check isValidClosePayloadForTest(payload(1000, ascii & "\x80")) ==
      refIsValidClosePayload(payload(1000, ascii & "\x80")), "bad byte reason n=" & $n
    check isValidClosePayloadForTest(payload(1000, ascii & "\xc3\x28")) ==
      refIsValidClosePayload(payload(1000, ascii & "\xc3\x28")), "bad seq reason n=" & $n
  check not isValidClosePayloadForTest(payload(1000, repeat('a', 124))), "reason over 123"
  check isValidClosePayloadForTest(payload(3000, "goodbye")), "code 3000"

testLongTokens()
testPunctuationFold()
testShortTokens()
testClosePayload()
if failed > 0:
  echo "FAILED: ", failed, " of ", passed + failed, " checks"
  quit(1)
echo "ok: ", passed, " checks"
