## Regression tests for `wsUnmaskPayload` (ws_simd.nim / ws_unmask_simd.h):
## every length across the 8/16/32-byte SIMD chunk boundaries, unaligned
## payload starts, and the nil / non-positive-length no-op guard. The C
## helper picks AVX2/SSE2/NEON at runtime, so these exercise whichever
## kernel this host selected against a scalar reference.

import std/unittest

import ../src/nim_usockets/ws_simd

proc scalarUnmask(buf: var seq[byte], off, len: int, key: array[4, char]) =
  for i in 0..<len:
    buf[off + i] = buf[off + i] xor byte(key[i and 3])

suite "ws_unmask SIMD":
  test "lengths across SIMD chunk boundaries match scalar reference":
    let key: array[4, char] = [char(0x37), char(0xfa), char(0x21), char(0x3d)]
    for len in [0, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 32, 33, 47, 48,
                63, 64, 65, 100, 127, 128, 129, 255, 256, 1024, 4097]:
      var buf = newSeq[byte](len)
      var expect = newSeq[byte](len)
      for i in 0..<len:
        buf[i] = byte((i * 7 + 3) and 0xFF)
      expect = buf
      scalarUnmask(expect, 0, len, key)
      if len > 0:
        wsUnmaskPayload(cast[ptr char](addr buf[0]), len, key)
      check buf == expect

  test "unaligned payload start (offset 1 and 3) matches scalar reference":
    let key: array[4, char] = [char(0xDE), char(0xAD), char(0xBE), char(0xEF)]
    for off in [1, 3]:
      for len in [16, 17, 32, 33, 64, 65, 100]:
        var buf = newSeq[byte](off + len)
        var expect = buf
        for i in 0..<buf.len:
          buf[i] = byte((i * 11 + 5) and 0xFF)
        expect = buf
        scalarUnmask(expect, off, len, key)
        wsUnmaskPayload(cast[ptr char](addr buf[off]), len, key)
        check buf == expect

  test "double unmask restores original bytes":
    let key: array[4, char] = [char(0x37), char(0xfa), char(0x21), char(0x3d)]
    var buf = newSeq[byte](100)
    for i in 0..<buf.len:
      buf[i] = byte(i)
    let original = buf
    wsUnmaskPayload(cast[ptr char](addr buf[0]), buf.len, key)
    check buf != original
    wsUnmaskPayload(cast[ptr char](addr buf[0]), buf.len, key)
    check buf == original

  test "nil payload and non-positive length are no-ops":
    let key: array[4, char] = ['a', 'b', 'c', 'd']
    wsUnmaskPayload(nil, 0, key)
    wsUnmaskPayload(nil, -1, key)
    var buf = newSeq[byte](4)
    buf = @[1'u8, 2, 3, 4]
    wsUnmaskPayload(cast[ptr char](addr buf[0]), 0, key)
    wsUnmaskPayload(cast[ptr char](addr buf[0]), -5, key)
    check buf == @[1'u8, 2, 3, 4]
