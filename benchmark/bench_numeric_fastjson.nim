## Micro-benchmark: fastjson numeric scanning / parsing.
##
## Build (from repo root):
##   nim c -d:release --opt:speed --hints:off \
##     --path:nim_utils/src --path:vendor/nimsimd/src \
##     -o:/tmp/bench_numeric_fastjson benchmark/bench_numeric_fastjson.nim
##
## Measures `parseValue` for uint64 / float and `skipJsonValue` over
## digit runs of increasing length, so a vectorized digit-scan prologue
## can be judged against the scalar pair loops on typical (2-19 digit)
## and long (30-100 digit) numbers. `skipJsonValue` exercises
## `skipJsonNumber` (pure scan, no conversion).

import std/[monotimes, strformat, strutils]

import nim_utils/nim_fastjson/direct_engine

proc nowNs(): int64 {.inline.} = getMonoTime().ticks

proc timeIt(label: string, iters: int, f: proc(): int): float =
  var sink = 0
  for _ in 0..<min(iters, 1000): sink += f()
  let t0 = nowNs()
  for _ in 0..<iters: sink += f()
  let dt = float(nowNs() - t0) / float(iters)
  echo fmt"{label:<42} {dt:9.2f} ns/op (sink={sink})"
  dt

const Iters = 2_000_000

for digits in [2, 6, 10, 19]:
  let s = "1" & "23456789".repeat(digits div 8 + 1)[0..<digits - 1]
  discard timeIt(fmt"parseValue uint64, {digits} digits", Iters, proc(): int =
    var i = 0
    var v: uint64
    parseValue(s, i, v)
    int(v and 1))

for digits in [6, 12, 20]:
  let s = "1234567890.1234567890"[0..<digits]
  discard timeIt(fmt"parseValue float, {digits} digits", Iters, proc(): int =
    var i = 0
    var v: float64
    parseValue(s, i, v)
    if v > 0: 1 else: 0)

for digits in [10, 30, 100]:
  let s = "1234567890".repeat(digits div 10 + 1)[0..<digits]
  discard timeIt(fmt"skipJsonValue number, {digits} digits", Iters, proc(): int =
    var i = 0
    skipJsonValue(s, i)
    i)

let arr = "[" & "12345678901234567890,".repeat(999) & "12345678901234567890]"
discard timeIt("skipJsonValue array of 1000 x 20-digit numbers", 200_000, proc(): int =
  var i = 0
  skipJsonValue(arr, i)
  i)
