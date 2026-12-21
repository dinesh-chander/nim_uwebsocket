import std/unittest

import ../src/nim_utils/helpers/[fast_map, fast_set]

suite "fast_map/fast_set tombstone compaction":
  test "string map survives delete-time compaction and keeps views valid":
    let map = newFastMap[string]()
    for i in 0 ..< 2048:
      check map.put("key-" & $i, "value-" & $i)
    var before: fast_map.FastStringView
    check map.tryGetView("key-2047", before)
    # Delete 90%: tombstones outnumber live entries, triggering a rebuild.
    for i in 0 ..< 1843:
      check map.del("key-" & $i)
    check map.len == 205
    # A view taken before compaction still points into the arena.
    check $before == "value-2047"
    for i in 1843 ..< 2048:
      check map.get("key-" & $i, "") == "value-" & $i
    for i in 0 ..< 1843:
      check not map.contains("key-" & $i)
    # Table still accepts fresh keys after compaction.
    for i in 0 ..< 512:
      check map.put("new-" & $i, "fresh-" & $i)
    check map.len == 717
    for i in 0 ..< 512:
      check map.get("new-" & $i, "") == "fresh-" & $i
    map.close()

  test "string map compaction preserves caller-hash entries":
    let map = newFastMap[string]()
    const foreign = 0xDEAD_BEEF_CAFE_1234'u64
    check map.putHashed("foreign", foreign, "found")
    for i in 0 ..< 2048:
      check map.put("key-" & $i, "value-" & $i)
    for i in 0 ..< 1843:
      check map.del("key-" & $i)
    # hashConsistent is still false and the foreign-hash entry is findable
    # by plain lookup and by its caller hash after the rebuild.
    check map.contains("foreign")
    check map.get("foreign", "") == "found"
    var view: fast_map.FastStringView
    check map.tryGetViewHashed("foreign", foreign, view)
    check $view == "found"
    check map.del("foreign")
    check not map.contains("foreign")
    map.close()

  test "int64 map survives delete-time compaction":
    let map = newFastMap[int64]()
    for i in 0 ..< 2048:
      check map.put("key-" & $i, int64(i))
    for i in 0 ..< 1843:
      check map.del("key-" & $i)
    check map.len == 205
    for i in 1843 ..< 2048:
      check map.get("key-" & $i, -1) == int64(i)
    for i in 0 ..< 1843:
      check not map.contains("key-" & $i)
    map.close()

  test "generic map survives delete-time compaction":
    let map = newFastMap[int]()
    for i in 0 ..< 2048:
      check map.put("key-" & $i, i)
    for i in 0 ..< 1843:
      check map.del("key-" & $i)
    check map.len == 205
    for i in 1843 ..< 2048:
      check map.get("key-" & $i, -1) == i
    for i in 0 ..< 1843:
      check not map.contains("key-" & $i)
    for i in 0 ..< 512:
      check map.put("new-" & $i, i + 10000)
    check map.len == 717
    map.close()

  test "set survives delete-time compaction via string and view keys":
    let setObj = newFastSet()
    for i in 0 ..< 2048:
      check setObj.incl("key-" & $i)
    for i in 0 ..< 1843:
      check setObj.excl("key-" & $i)
    check setObj.len == 205
    for i in 1843 ..< 2048:
      check setObj.contains("key-" & $i)
    for i in 0 ..< 1843:
      check not setObj.contains("key-" & $i)
    for i in 0 ..< 512:
      check setObj.inclView(fast_set.toFastStringView("new-" & $i))
    check setObj.len == 717
    for i in 0 ..< 512:
      check setObj.contains("new-" & $i)
    setObj.close()
