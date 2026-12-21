type
  JsonBuilder* = object
    buf*: string

const DigitPairs = block:
  var s = ""
  for i in 0 ..< 100:
    if i < 10:
      s.add('0')
    s.add($i)
  s

proc appendCopy(buf: var string, src: string, startPos, len: int) {.inline.} =
  if len <= 0:
    return
  let dstPos = buf.len
  buf.setLen(dstPos + len)
  when nimvm:
    for i in 0 ..< len:
      buf[dstPos + i] = src[startPos + i]
  else:
    copyMem(addr buf[dstPos], unsafeAddr src[startPos], len)

## Append the decimal representation of an int to a buffer without allocation.
proc fastIntToStr*(n: int, buf: var string) {.inline.} =
  if n == 0:
    buf.add('0')
    return

  var num = n.int64
  if num < 0:
    if num == low(int64):
      buf.add("-9223372036854775808")
      return
    buf.add('-')
    num = -num

  var digits: array[24, char]
  var p = 0
  while num != 0:
    let idx = int(num mod 100)
    digits[p] = DigitPairs[idx * 2 + 1]
    inc p
    digits[p] = DigitPairs[idx * 2]
    inc p
    num = num div 100

  if digits[p - 1] == '0':
    dec p

  let at = buf.len
  buf.setLen(at + p)
  var dst = at
  var i = p - 1
  while i >= 0:
    buf[dst] = digits[i]
    inc dst
    dec i

## Create a JsonBuilder with a preallocated buffer.
proc initJsonBuilder*(capacity: int = 256): JsonBuilder =
  JsonBuilder(buf: newStringOfCap(capacity))

## Append a raw string to the builder without escaping.
proc add*(b: var JsonBuilder, s: string) {.inline.} =
  b.buf.add(s)

proc addJsonUnicodeEscape(b: var JsonBuilder, ch: char) {.inline.} =
  const HexDigits = "0123456789abcdef"
  let code = ord(ch)
  b.buf.add("\\u00")
  b.buf.add(HexDigits[(code shr 4) and 0x0f])
  b.buf.add(HexDigits[code and 0x0f])

const
  jsonEscapeByteHighBits = 0x8080808080808080'u64
  jsonEscapeByteLowMask = 0x0101010101010101'u64
  jsonEscapeControlFloor = 0x2020202020202020'u64
  jsonEscapeQuoteMask = 0x2222222222222222'u64
  jsonEscapeSlashMask = 0x5c5c5c5c5c5c5c5c'u64

proc jsonEscapeHasZeroByte(word: uint64): bool {.inline.} =
  ((word - jsonEscapeByteLowMask) and (not word) and jsonEscapeByteHighBits) != 0

proc nextJsonEscapeByte(value: string, start: int): int {.inline.} =
  ## Index of the first JSON-unsafe byte (control byte, `"`, or `\\`)
  ## at or after `start`, or `value.len` when none. SWAR scan tests 8
  ## bytes per uint64; a scalar loop resolves the break chunk and the
  ## short tail. Bytes >= 0x80 are safe and copied verbatim.
  let vlen = value.len
  var idx = start
  # Scalar pre-check for the first two bytes: escape-dense strings hit
  # here and never pay for a chunk load.
  if idx < vlen:
    let c0 = value[idx]
    if ord(c0) < 0x20 or c0 == '"' or c0 == '\\':
      return idx
  if idx + 1 < vlen:
    let c1 = value[idx + 1]
    if ord(c1) < 0x20 or c1 == '"' or c1 == '\\':
      return idx + 1
  while idx + 8 <= vlen:
    var chunk: uint64
    copyMem(addr chunk, unsafeAddr value[idx], 8)
    if jsonEscapeHasZeroByte(chunk xor jsonEscapeQuoteMask) or
       jsonEscapeHasZeroByte(chunk xor jsonEscapeSlashMask) or
       ((chunk - jsonEscapeControlFloor) and (not chunk) and
        jsonEscapeByteHighBits) != 0'u64:
      break
    idx += 8
  while idx < vlen:
    let c = value[idx]
    if ord(c) < 0x20 or c == '"' or c == '\\':
      return idx
    inc idx
  vlen

## Append a string as a quoted, JSON-escaped value.
proc addEscaped*(b: var JsonBuilder, s: string) =
  b.buf.add('"')
  var i = 0
  while i < s.len:
    let hit = nextJsonEscapeByte(s, i)
    if hit >= s.len:
      appendCopy(b.buf, s, i, s.len - i)
      break
    if hit > i:
      appendCopy(b.buf, s, i, hit - i)
    case s[hit]
    of '"':
      b.buf.add("\\\"")
    of '\\':
      b.buf.add("\\\\")
    of '\n':
      b.buf.add("\\n")
    of '\r':
      b.buf.add("\\r")
    of '\t':
      b.buf.add("\\t")
    else:
      b.addJsonUnicodeEscape(s[hit])
    i = hit + 1
  b.buf.add('"')

## Append an int as a JSON number.
proc addInt*(b: var JsonBuilder, v: int) {.inline.} =
  fastIntToStr(v, b.buf)

## Append a bool as a JSON literal.
proc addBool*(b: var JsonBuilder, v: bool) {.inline.} =
  b.buf.add(if v: "true" else: "false")

## Consume the builder and return the completed JSON string.
proc finish*(b: sink JsonBuilder): string {.inline.} =
  move(b.buf)
