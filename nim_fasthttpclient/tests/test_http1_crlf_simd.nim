## Equivalence tests for the SIMD-routed CRLF scans in `http1.nim`:
## `findCrLfCrLf` and `hasHeaderTerminatorWithinCap` (two-buffer, capped)
## against a scalar `find` reference, including terminators straddling
## the buf/data boundary and long ASCII spans crossing vector chunks.

import std/[strutils]
import nim_fasthttpclient/http1

var passed = 0
var failed = 0

template check(cond: bool, msg: string) =
  if cond:
    passed += 1
  else:
    failed += 1
    echo "FAIL: ", msg

proc scalarFindCrLfCrLf(data: string, start: int): int =
  data.find("\r\n\r\n", start)

for n in [0, 1, 3, 4, 15, 16, 17, 31, 32, 33, 47, 48, 63, 64, 65, 100, 200]:
  let pad = repeat('x', n)
  check findCrLfCrLf(pad & "\r\n\r\n") == scalarFindCrLfCrLf(pad & "\r\n\r\n", 0),
    "terminator after " & $n & " ASCII bytes"
  check findCrLfCrLf(pad & "\r\nX\r\n") == -1, "no terminator, lone CRLFs " & $n
  check findCrLfCrLf(pad & "\r\n\r") == -1, "truncated terminator " & $n
  check findCrLfCrLf("A" & pad & "\r\n\r\n", 2) ==
    scalarFindCrLfCrLf("A" & pad & "\r\n\r\n", 2), "start offset " & $n
  check findCrLfCrLf(pad & "\r\n\r\ntail", 0) == n, "terminator index " & $n

check findCrLfCrLf("") == -1, "empty"
check findCrLfCrLf("\r\n\r\n") == 0, "terminator at 0"
check findCrLfCrLf("\r\n\r\n", 1) == -1, "start past terminator"
check findCrLfCrLf("\r\n\r\n", 4) == -1, "start at end"

# Two-buffer cap check: terminator in buf, in data, straddling, or absent.
proc capCheck(buf, data: string, expect: bool, msg: string) =
  if data.len == 0:
    check hasHeaderTerminatorWithinCap(buf, nil, 0) == expect, msg
  else:
    check hasHeaderTerminatorWithinCap(buf, cast[cstring](addr data[0]),
        cint(data.len)) == expect, msg

capCheck("HTTP/1.1 200 OK\r\n\r\n", "body", true, "terminator in buf")
capCheck("HTTP/1.1 200 OK\r\n", "\r\nbody", true, "terminator in data")
capCheck("HTTP/1.1 200 OK\r", "\n\r\nbody", true, "straddle at 1 byte")
capCheck("HTTP/1.1 200 OK\r\n", "\r\nbody", true, "straddle at 2 bytes")
capCheck("HTTP/1.1 200 OK\r\n\r", "\nbody", true, "straddle at 3 bytes")
capCheck("HTTP/1.1 200 OK\r\nX", "\r\nbody", false, "no straddle terminator")
capCheck(repeat('x', 100), repeat('y', 100), false, "no terminator in either")
capCheck(repeat('x', 100) & "\r\n\r\n", "", true, "data empty, buf terminator")
check hasHeaderTerminatorWithinCap("a\r\n\r\nb", nil, 0), "nil data falls back to buf"
check not hasHeaderTerminatorWithinCap("abc", nil, 0), "nil data, no terminator"

if failed > 0:
  echo "FAILED: ", failed, " of ", passed + failed, " checks"
  quit(1)
echo "ok: ", passed, " checks"
