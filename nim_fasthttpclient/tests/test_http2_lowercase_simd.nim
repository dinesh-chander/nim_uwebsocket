## Equivalence tests for the SIMD `isLowercaseAscii` scan in `http2.nim`:
## uppercase bytes at every position across the 16-byte boundary and
## every byte value, against the scalar definition (only A-Z reject).

import std/strutils
import nim_fasthttpclient/http2

var passed = 0
var failed = 0

template check(cond: bool, msg: string) =
  if cond:
    passed += 1
  else:
    failed += 1
    echo "FAIL: ", msg

proc refIsLowercaseAscii(s: string): bool =
  for c in s:
    if c >= 'A' and c <= 'Z':
      return false
  true

for n in [0, 1, 2, 15, 16, 17, 31, 32, 33, 47, 48, 49, 64, 65, 100]:
  let clean = repeat('a', n)
  check isLowercaseAscii(clean) == refIsLowercaseAscii(clean), "clean n=" & $n
  check isLowercaseAscii(repeat('`', n)) == refIsLowercaseAscii(repeat('`', n)),
    "backtick n=" & $n
  check isLowercaseAscii(repeat('{', n)) == refIsLowercaseAscii(repeat('{', n)),
    "brace n=" & $n
  for pos in 0 ..< n:
    var s = clean
    s[pos] = 'A'
    check isLowercaseAscii(s) == refIsLowercaseAscii(s), "A at " & $pos & "/" & $n
    s[pos] = 'Z'
    check isLowercaseAscii(s) == refIsLowercaseAscii(s), "Z at " & $pos & "/" & $n
    s[pos] = '@'
    check isLowercaseAscii(s) == refIsLowercaseAscii(s), "@ at " & $pos & "/" & $n
    s[pos] = '['
    check isLowercaseAscii(s) == refIsLowercaseAscii(s), "[ at " & $pos & "/" & $n

for b in 0 .. 255:
  var s = repeat('a', 40)
  s[17] = char(b)
  check isLowercaseAscii(s) == refIsLowercaseAscii(s), "byte " & $b & " at 17"
  s[39] = char(b)
  check isLowercaseAscii(s) == refIsLowercaseAscii(s), "byte " & $b & " at 39"

check not isLowercaseAscii("Access-Control-Allow-Origin"), "long header with uppercase"
check isLowercaseAscii("access-control-allow-origin"), "long lowercase header"

if failed > 0:
  echo "FAILED: ", failed, " of ", passed + failed, " checks"
  quit(1)
echo "ok: ", passed, " checks"
