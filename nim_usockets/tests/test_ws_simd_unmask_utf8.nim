## Equivalence tests for the SIMD-routed server paths in `http.nim`:
## `unmaskInPlace` / `unmaskWebSocketPayload` (via `wsUnmaskPayload`) and
## `validateUtf8Strict` / `validateUtf8Bytes` (vector ASCII pre-scan with
## the scalar validator authoritative on high-byte chunks). Each SIMD
## path is checked against an independent scalar reference over lengths
## crossing the 8/16/32-byte chunk boundaries, unaligned starts, ASCII
## runs before multibyte/invalid sequences, and invalid UTF-8 classes.

import std/unittest

include ../src/nim_usockets/http

proc toBytes(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i in 0 ..< s.len:
    result[i] = byte(s[i])

proc scalarUnmask(buf: var seq[byte], off, len: int, key: array[4, byte]) =
  for i in 0 ..< len:
    buf[off + i] = buf[off + i] xor key[i and 3]

proc scalarValidateUtf8(data: openArray[byte], start: int, length: int): int =
  ## Independent scalar reference: first error index relative to `start`,
  ## -1 when valid. Rejects overlongs, surrogates, and cp > U+10FFFF.
  var i = 0
  while i < length:
    let b = data[start + i]
    if b <= 0x7F:
      inc i
    elif b >= 0xC2 and b <= 0xDF:
      if i + 1 >= length or (data[start + i + 1] and 0xC0) != 0x80:
        return i
      i += 2
    elif b >= 0xE0 and b <= 0xEF:
      if i + 2 >= length or (data[start + i + 1] and 0xC0) != 0x80 or
          (data[start + i + 2] and 0xC0) != 0x80:
        return i
      let cp = (uint32(b and 0x0F) shl 12) or
               (uint32(data[start + i + 1] and 0x3F) shl 6) or
               uint32(data[start + i + 2] and 0x3F)
      if cp < 0x800 or (cp >= 0xD800 and cp <= 0xDFFF):
        return i
      i += 3
    elif b >= 0xF0 and b <= 0xF4:
      if i + 3 >= length or (data[start + i + 1] and 0xC0) != 0x80 or
          (data[start + i + 2] and 0xC0) != 0x80 or
          (data[start + i + 3] and 0xC0) != 0x80:
        return i
      let cp = (uint32(b and 0x07) shl 18) or
               (uint32(data[start + i + 1] and 0x3F) shl 12) or
               (uint32(data[start + i + 2] and 0x3F) shl 6) or
               uint32(data[start + i + 3] and 0x3F)
      if cp < 0x10000 or cp > 0x10FFFF:
        return i
      i += 4
    else:
      return i
  -1

proc utf8Check(s: string) =
  let bytes = toBytes(s)
  check validateUtf8Strict(s) == scalarValidateUtf8(bytes, 0, bytes.len)
  check validateUtf8Bytes(bytes, 0, bytes.len) == scalarValidateUtf8(bytes, 0, bytes.len)

suite "http unmask SIMD equivalence":
  test "unmaskInPlace matches scalar reference across lengths and offsets":
    let keys: array[4, array[4, byte]] = [
      [0x37'u8, 0xfa, 0x21, 0x3d],
      [0x00'u8, 0x00, 0x00, 0x00],
      [0xFF'u8, 0xFF, 0xFF, 0xFF],
      [0xDE'u8, 0xAD, 0xBE, 0xEF],
    ]
    for key in keys:
      for off in [0, 1, 3, 5, 7]:
        for len in [0, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 32, 33, 47, 48,
                    63, 64, 65, 100, 127, 128, 129, 255, 256, 1024, 4097]:
          var buf = newSeq[byte](off + len + 3)
          var expect = buf
          for j in 0 ..< buf.len:
            buf[j] = byte((j * 7 + 3) and 0xFF)
          expect = buf
          scalarUnmask(expect, off, len, key)
          unmaskInPlace(buf, off, len, key[0], key[1], key[2], key[3])
          check buf == expect

  test "unmaskWebSocketPayload matches scalar reference across lengths and offsets":
    let key: array[4, byte] = [0x37'u8, 0xfa, 0x21, 0x3d]
    for off in [0, 1, 3, 5]:
      for len in [0, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 32, 33, 48,
                  64, 65, 100, 128, 256, 1024]:
        var buf = newSeq[byte](off + len)
        for j in 0 ..< buf.len:
          buf[j] = byte((j * 11 + 5) and 0xFF)
        var expect = buf
        scalarUnmask(expect, off, len, key)
        let got = unmaskWebSocketPayload(buf, off, len, key[0], key[1], key[2], key[3])
        var expectStr = newStringUninit(len)
        if len > 0:
          copyMem(addr expectStr[0], addr expect[off], len)
        check got == expectStr

suite "http UTF-8 SIMD pre-scan equivalence":
  test "ASCII strings of all chunk-boundary lengths validate":
    for n in 0 .. 130:
      utf8Check(repeat('A', n))
      utf8Check(repeat("ab\x7F\x01", max(1, n div 4)))

  test "valid multibyte sequences, alone and after ASCII runs":
    for prefixLen in [0, 1, 15, 16, 17, 31, 32, 33, 47, 48, 63, 64, 65, 100]:
      let prefix = repeat('x', prefixLen)
      utf8Check(prefix & "\xC3\xA9")            # 2-byte
      utf8Check(prefix & "\xE2\x82\xAC")        # 3-byte
      utf8Check(prefix & "\xF0\x9F\x98\x80")    # 4-byte
      utf8Check(prefix & "\xC3\xA9\xE2\x82\xAC\xF0\x9F\x98\x80")
      utf8Check(prefix & "\xDF\xBF")            # largest 2-byte lead
      utf8Check(prefix & "\xF4\x8F\xBF\xBF")    # U+10FFFF

  test "invalid sequences at chunk boundaries":
    for prefixLen in [0, 1, 15, 16, 17, 31, 32, 33, 47, 48, 63, 64, 65, 100]:
      let prefix = repeat('x', prefixLen)
      utf8Check(prefix & "\x80")                # bare continuation
      utf8Check(prefix & "\xC0\xAF")            # overlong
      utf8Check(prefix & "\xC1\xBF")            # overlong lead
      utf8Check(prefix & "\xED\xA0\x80")        # surrogate
      utf8Check(prefix & "\xF4\x90\x80\x80")    # above U+10FFFF
      utf8Check(prefix & "\xF5\x80\x80\x80")    # invalid lead
      utf8Check(prefix & "\xC3\x28")            # bad continuation
      utf8Check(prefix & "\xC3")                # truncated 2-byte
      utf8Check(prefix & "\xE2\x82")            # truncated 3-byte
      utf8Check(prefix & "\xF0\x9F\x98")        # truncated 4-byte
      utf8Check(prefix & "\xE0\x80\x80")        # overlong 3-byte
      utf8Check(prefix & "\xF0\x80\x80\x80")    # overlong 4-byte

  test "every single byte and high-byte lead classes":
    for v in 0 .. 255:
      utf8Check($char(v))
    for lead in [0xC2'u8, 0xE0, 0xE1, 0xEC, 0xED, 0xEE, 0xEF, 0xF0, 0xF1, 0xF4]:
      utf8Check($char(lead))
      utf8Check($char(lead) & $char(0x80))

  test "validateUtf8Bytes honors start offset":
    let pad = repeat('p', 20)
    for s in ["Hello", "\xC3\xA9", "\x80", "\xE2\x82\xAC", "\xED\xA0\x80"]:
      let data = toBytes(pad & s & "tail")
      check validateUtf8Bytes(data, pad.len, s.len) ==
        scalarValidateUtf8(data, pad.len, s.len)
