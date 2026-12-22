## Micro-benchmark: FastMap / FastSet insert-delete churn (PERF-UTIL-002).
##
## Covers the tombstone paths bulk-insert benches do not: delete-then-lookup
## (probe length after many deletes), delete/reinsert churn with fresh keys
## per round, and same-key delete/reinsert. Bulk insert is included as a
## regression guard for tombstone compaction. All keys/values are
## pre-generated so timed loops measure table probes, not string building.
##
## Build (from repo root):
##   nim c -d:release -d:danger --opt:speed --mm:arc --hints:off \
##     --path:nim_utils/src --path:vendor/nimsimd/src \
##     -o:/tmp/bench_fastmap_churn benchmark/bench_fastmap_churn.nim
## Run: /tmp/bench_fastmap_churn [scale]   (default scale: 10000)

import std/[monotimes, os, strformat, strutils]

import nim_utils/helpers/fast_map
import nim_utils/helpers/fast_set

proc nowNs(): int64 {.inline.} = getMonoTime().ticks

proc fmtNs(ns: float): string =
  if ns < 1000: fmt"{ns:.1f} ns"
  elif ns < 1_000_000: fmt"{ns / 1000:.1f} us"
  else: fmt"{ns / 1_000_000:.2f} ms"

# Flat key table: keyAt(gen, i) = keys[gen * n + i].
proc makeKeys(n, gens: int): seq[string] =
  result = newSeqOfCap[string](n * gens)
  for g in 0 ..< gens:
    for i in 0 ..< n:
      result.add("k" & $g & "_" & $i)

proc makeVals(n: int): seq[string] =
  result = newSeqOfCap[string](n)
  for i in 0 ..< n:
    result.add("v" & $i)

var sink = 0

proc fail(msg: string) {.noreturn.} =
  echo "FAIL ", msg
  quit(1)

proc benchMapBulkInsert(n: int, reps: int) =
  let keys = makeKeys(n, 1)
  let vals = makeVals(n)
  var total: int64
  for r in 0 ..< reps:
    let m = newFastMap[string](n)
    let t0 = nowNs()
    for i in 0 ..< n:
      discard m.put(keys[i], vals[i])
    total += nowNs() - t0
    sink += m.len
  echo fmt"  map bulk-insert      n={n:<7} {fmtNs(total.float / (reps * n).float):>10} /op"

proc benchMapDeleteThenLookup(n: int, reps: int) =
  # Fill, delete 90%, then lookup survivors (hit) and deleted keys (miss).
  # No insert after the deletes, so only delete-time compaction can help.
  let keys = makeKeys(n, 1)
  let vals = makeVals(n)
  let cut = n * 9 div 10
  var hitTotal: int64
  var missTotal: int64
  for r in 0 ..< reps:
    let m = newFastMap[string](n)
    for i in 0 ..< n:
      discard m.put(keys[i], vals[i])
    for i in 0 ..< cut:
      discard m.del(keys[i])
    if m.len != n - cut: fail("map delete-then-lookup len")
    var t0 = nowNs()
    for _ in 0 ..< 4:
      for i in cut ..< n:
        if m.contains(keys[i]): inc sink
    hitTotal += nowNs() - t0
    t0 = nowNs()
    for _ in 0 ..< 4:
      for i in 0 ..< cut:
        if m.contains(keys[i]): inc sink
    missTotal += nowNs() - t0
  echo fmt"  map del90+hit        n={n:<7} {fmtNs(hitTotal.float / (reps * 4 * (n - cut)).float):>10} /op"
  echo fmt"  map del90+miss       n={n:<7} {fmtNs(missTotal.float / (reps * 4 * cut).float):>10} /op"

proc benchMapChurnFresh(n: int, rounds: int) =
  # Each round: delete the first half, insert a fresh generation for the
  # first half. Tombstones accumulate unless compaction reclaims them.
  let keys = makeKeys(n, rounds + 1)
  let vals = makeVals(n)
  let m = newFastMap[string](n)
  for i in 0 ..< n:
    discard m.put(keys[i], vals[i])
  let t0 = nowNs()
  for r in 1 .. rounds:
    for i in 0 ..< n div 2:
      discard m.del(keys[(r - 1) * n + i])
    for i in 0 ..< n div 2:
      discard m.put(keys[r * n + i], vals[i])
    # Verify both halves after each round: the fresh first half of
    # generation r and the surviving second half of generation 0
    # (only first halves are ever re-inserted).
    for i in 0 ..< n div 2:
      if not m.contains(keys[r * n + i]): fail("map churn-fresh fresh half r=" & $r & " i=" & $i)
      if not m.contains(keys[(n div 2) + i]): fail("map churn-fresh survivor half r=" & $r & " i=" & $i)
      inc sink
    if m.len != n: fail("map churn-fresh len r=" & $r)
  let dt = nowNs() - t0
  echo fmt"  map churn-fresh      n={n:<7} rounds={rounds:<3} {fmtNs(dt.float / (rounds * n * 3).float):>10} /op"

proc benchMapChurnSameKey(n: int, rounds: int) =
  let keys = makeKeys(n, 1)
  let vals = makeVals(n)
  let m = newFastMap[string](n)
  for i in 0 ..< n:
    discard m.put(keys[i], vals[i])
  let t0 = nowNs()
  for _ in 0 ..< rounds:
    for i in 0 ..< n:
      discard m.del(keys[i])
      discard m.put(keys[i], vals[i])
  let dt = nowNs() - t0
  if m.len != n: fail("map churn-same-key len")
  echo fmt"  map churn-same-key   n={n:<7} rounds={rounds:<3} {fmtNs(dt.float / (rounds * n * 2).float):>10} /op"

proc benchSetBulkInsert(n: int, reps: int) =
  let keys = makeKeys(n, 1)
  var total: int64
  for r in 0 ..< reps:
    let s = newFastSet(n)
    let t0 = nowNs()
    for i in 0 ..< n:
      discard s.incl(keys[i])
    total += nowNs() - t0
    sink += s.len
  echo fmt"  set bulk-insert      n={n:<7} {fmtNs(total.float / (reps * n).float):>10} /op"

proc benchSetDeleteThenLookup(n: int, reps: int) =
  let keys = makeKeys(n, 1)
  let cut = n * 9 div 10
  var hitTotal: int64
  var missTotal: int64
  for r in 0 ..< reps:
    let s = newFastSet(n)
    for i in 0 ..< n:
      discard s.incl(keys[i])
    for i in 0 ..< cut:
      discard s.excl(keys[i])
    if s.len != n - cut: fail("set delete-then-lookup len")
    var t0 = nowNs()
    for _ in 0 ..< 4:
      for i in cut ..< n:
        if s.contains(keys[i]): inc sink
    hitTotal += nowNs() - t0
    t0 = nowNs()
    for _ in 0 ..< 4:
      for i in 0 ..< cut:
        if s.contains(keys[i]): inc sink
    missTotal += nowNs() - t0
  echo fmt"  set del90+hit        n={n:<7} {fmtNs(hitTotal.float / (reps * 4 * (n - cut)).float):>10} /op"
  echo fmt"  set del90+miss       n={n:<7} {fmtNs(missTotal.float / (reps * 4 * cut).float):>10} /op"

proc benchSetChurnFresh(n: int, rounds: int) =
  let keys = makeKeys(n, rounds + 1)
  let s = newFastSet(n)
  for i in 0 ..< n:
    discard s.incl(keys[i])
  let t0 = nowNs()
  for r in 1 .. rounds:
    for i in 0 ..< n div 2:
      discard s.excl(keys[(r - 1) * n + i])
    for i in 0 ..< n div 2:
      discard s.incl(keys[r * n + i])
    # Verify both halves after each round: the fresh first half of
    # generation r and the surviving second half of generation 0
    # (only first halves are ever re-inserted).
    for i in 0 ..< n div 2:
      if not s.contains(keys[r * n + i]): fail("set churn-fresh fresh half r=" & $r & " i=" & $i)
      if not s.contains(keys[(n div 2) + i]): fail("set churn-fresh survivor half r=" & $r & " i=" & $i)
      inc sink
    if s.len != n: fail("set churn-fresh len r=" & $r)
  let dt = nowNs() - t0
  echo fmt"  set churn-fresh      n={n:<7} rounds={rounds:<3} {fmtNs(dt.float / (rounds * n * 3).float):>10} /op"

proc benchSetChurnSameKey(n: int, rounds: int) =
  let keys = makeKeys(n, 1)
  let s = newFastSet(n)
  for i in 0 ..< n:
    discard s.incl(keys[i])
  let t0 = nowNs()
  for _ in 0 ..< rounds:
    for i in 0 ..< n:
      discard s.excl(keys[i])
      discard s.incl(keys[i])
  let dt = nowNs() - t0
  if s.len != n: fail("set churn-same-key len")
  echo fmt"  set churn-same-key   n={n:<7} rounds={rounds:<3} {fmtNs(dt.float / (rounds * n * 2).float):>10} /op"

when isMainModule:
  var n = 10_000
  if paramCount() >= 1:
    n = paramStr(1).parseInt()
  let reps = if n <= 1_000: 20 elif n <= 10_000: 5 else: 2
  let rounds = if n <= 1_000: 20 elif n <= 10_000: 5 else: 2
  echo "=== FastMap/FastSet churn (PERF-UTIL-002) n=", n, " sink=", sink, " ==="
  benchMapBulkInsert(n, reps)
  benchMapDeleteThenLookup(n, reps)
  benchMapChurnFresh(n, rounds)
  benchMapChurnSameKey(n, rounds)
  benchSetBulkInsert(n, reps)
  benchSetDeleteThenLookup(n, reps)
  benchSetChurnFresh(n, rounds)
  benchSetChurnSameKey(n, rounds)
  echo "sink=", sink
