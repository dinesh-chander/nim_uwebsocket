## Equivalence tests for the SIMD byte-set scans in `validation.nim`:
## every predicate against a scalar reference, with bad bytes placed at
## every position of strings crossing the 16-byte vector boundary and
## with every byte value 0x00..0xFF embedded in a long clean string.

import std/strutils
import nim_fasthttpclient/validation

var passed = 0
var failed = 0

template check(cond: bool, msg: string) =
  if cond:
    passed += 1
  else:
    failed += 1
    echo "FAIL: ", msg

proc refContainsCRLF(s: string): bool =
  for c in s:
    if c == '\r' or c == '\n' or c == '\0':
      return true
  false

proc refContainsNullByte(s: string): bool =
  for c in s:
    if c == '\0':
      return true
  false

proc refIsValidHeaderValue(v: string): bool =
  if v.len > MaxHeaderValueLen:
    return false
  for c in v:
    if c == '\r' or c == '\n' or c == '\0':
      return false
    if c < ' ' and c != '\t':
      return false
  true

proc refIsValidPath(p: string): bool =
  if p.len == 0 or p[0] != '/':
    return false
  for c in p:
    if c <= ' ' or c == '\x7f' or c == '#':
      return false
  true

proc refIsValidHost(h: string): bool =
  if h.len == 0 or h.len > 253:
    return false
  var labelLen = 0
  var lastWasDot = false
  var labelStart = true
  var lastChar = '\0'
  for c in h:
    if c == '\r' or c == '\n' or c == '\0' or c <= ' ' or c > '~':
      return false
    if c == '/' or c == '\\' or c == '@' or c == ':' or c == '[' or c == ']' or
       c == '?' or c == '#':
      return false
    if c == '.':
      if labelLen == 0 or lastChar == '-':
        return false
      labelLen = 0
      lastWasDot = true
      labelStart = true
      lastChar = c
      continue
    if not ((c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
            (c >= '0' and c <= '9') or c == '-'):
      return false
    inc labelLen
    if labelLen > 63:
      return false
    if labelStart and c == '-':
      return false
    labelStart = false
    lastWasDot = false
    lastChar = c
  if lastWasDot or lastChar == '-':
    return false
  true

proc makeString(n: int, fill: char): string =
  result = newString(n)
  for i in 0 ..< n:
    result[i] = fill

for n in [0, 1, 2, 15, 16, 17, 31, 32, 33, 47, 48, 49, 63, 64, 65, 100, 128, 255]:
  let clean = makeString(n, 'a')
  check containsCRLF(clean) == refContainsCRLF(clean), "containsCRLF clean n=" & $n
  check containsNullByte(clean) == refContainsNullByte(clean), "containsNullByte clean n=" & $n
  check isValidHeaderValue(clean) == refIsValidHeaderValue(clean), "headerValue clean n=" & $n
  let path = if n > 0: "/" & makeString(n - 1, 'a') else: ""
  check isValidPath(path) == refIsValidPath(path), "path clean n=" & $n
  let host = makeString(n, 'a')
  check isValidHost(host) == refIsValidHost(host), "host clean n=" & $n
  # Bad byte at every position.
  for pos in 0 ..< n:
    var s = clean
    s[pos] = '\r'
    check containsCRLF(s) == refContainsCRLF(s), "containsCRLF CR at " & $pos & "/" & $n
    s[pos] = '\0'
    check containsNullByte(s) == refContainsNullByte(s), "containsNullByte NUL at " & $pos & "/" & $n
    check isValidHeaderValue(s) == refIsValidHeaderValue(s), "headerValue NUL at " & $pos & "/" & $n
    var p = path
    if n > 0:
      p[pos] = '#'
      check isValidPath(p) == refIsValidPath(p), "path # at " & $pos & "/" & $n
    var h = host
    h[pos] = '/'
    check isValidHost(h) == refIsValidHost(h), "host / at " & $pos & "/" & $n

# Every byte value embedded in a long clean span.
for b in 0 .. 255:
  let c = char(b)
  let probe = makeString(40, 'a')
  var s = probe
  s[17] = c
  check containsCRLF(s) == refContainsCRLF(s), "containsCRLF byte " & $b
  check containsNullByte(s) == refContainsNullByte(s), "containsNullByte byte " & $b
  check isValidHeaderValue(s) == refIsValidHeaderValue(s), "headerValue byte " & $b
  var p = "/" & makeString(39, 'a')
  p[17] = c
  check isValidPath(p) == refIsValidPath(p), "path byte " & $b
  var h = makeString(40, 'a')
  h[17] = c
  check isValidHost(h) == refIsValidHost(h), "host byte " & $b
  # Same byte in the tail (position 39, past the last full chunk).
  s[39] = c
  check containsCRLF(s) == refContainsCRLF(s), "containsCRLF tail byte " & $b
  check isValidHeaderValue(s) == refIsValidHeaderValue(s), "headerValue tail byte " & $b
  p[39] = c
  check isValidPath(p) == refIsValidPath(p), "path tail byte " & $b
  h[39] = c
  check isValidHost(h) == refIsValidHost(h), "host tail byte " & $b

# Header-value edges the SIMD predicate must keep: tab and 0x7F valid,
# 0x80+ valid, controls invalid.
check isValidHeaderValue(makeString(32, '\t')), "headerValue all tabs"
check isValidHeaderValue(makeString(32, '\x7f')), "headerValue all DEL (valid)"
check isValidHeaderValue(makeString(32, '\x80')), "headerValue all 0x80 (valid)"
check not isValidHeaderValue(makeString(32, '\x1f')), "headerValue all 0x1F"
# Host pre-scan must not accept stateful failures it does not see.
check not isValidHost("-bad.example.com"), "host leading hyphen"
check not isValidHost("bad-.example.com"), "host trailing hyphen label"
check not isValidHost("a..b"), "host empty label"
check not isValidHost("bad.example.com-"), "host trailing hyphen"

if failed > 0:
  echo "FAILED: ", failed, " of ", passed + failed, " checks"
  quit(1)
echo "ok: ", passed, " checks"
