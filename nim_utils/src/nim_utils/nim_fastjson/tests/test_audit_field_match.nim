import std/[unittest, strutils]

import ../../nim_fastjson
import ../direct_engine

type
  ShortFields = object
    a: int
    id: int
    xyz: string
    name: string
    longFieldName: int

suite "audit: short field-name matching":
  test "1-3 byte field names match reliably":
    # spanEquals/strEqualsStatic load up to 4 bytes for 1-3 byte names; the
    # unloaded high bytes must not affect the comparison.
    let fj = initFastJson()
    for _ in 0 ..< 200:
      let parsed = fj.deserialize("""{"a":1,"id":42,"xyz":"ok","name":"n","longFieldName":7}""", ShortFields)
      check parsed.a == 1
      check parsed.id == 42
      check parsed.xyz == "ok"
      check parsed.name == "n"
      check parsed.longFieldName == 7

  test "escaped short keys still match":
    let fj = initFastJson()
    let parsed = fj.deserialize("""{"\u0069d":9,"xyz":"esc"}""", ShortFields)
    check parsed.id == 9
    check parsed.xyz == "esc"

  test "near-miss short names do not match":
    let fj = initFastJson()
    let parsed = fj.deserialize("""{"id":1,"ie":2,"xy":3}""", ShortFields)
    check parsed.id == 1
    check parsed.a == 0
    check parsed.xyz.len == 0
