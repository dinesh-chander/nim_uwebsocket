import std/unittest
import ../src/nim_express/[types, request, response]

proc makeNative(
  path: string,
  rawQuery: string = "",
  headers: openArray[(string, string)] = [],
  body: string = ""
): HttpRequest =
  new(result)
  result.methodKind = hmGet
  result.path = path
  result.queryStringRaw = rawQuery
  result.query = nil
  result.body = body
  if headers.len > 0:
    result.headers = newFastMap[string]()
    discard result.headers.reserve(max(8, headers.len * 2))
    for (key, value) in headers:
      result.headers[key] = value

suite "Audit fixes":
  test "queryInt overflow returns ok=false instead of raising":
    let req = newRequest(makeNative("/x", "n=99999999999999999999999999"))
    let coerced = req.queryInt("n")
    check not coerced.ok
    check coerced.error.reason == "invalid integer"

  test "getJsonBodyResult distinguishes invalid, oversize, empty and non-JSON":
    let invalid = newRequest(makeNative("/x", headers = [("content-type", "application/json")], body = "{bad"))
    check invalid.getJsonBodyResult().status == jbsInvalid
    check invalid.getJsonBody() == nil

    let oversize = newRequest(makeNative("/x", headers = [("content-type", "application/json")], body = """{"k":"xxxxxxxx"}"""))
    check oversize.getJsonBodyResult(maxBytes = 4).status == jbsTooLarge

    let empty = newRequest(makeNative("/x", headers = [("content-type", "application/json")]))
    check empty.getJsonBodyResult().status == jbsEmpty

    let plain = newRequest(makeNative("/x", headers = [("content-type", "text/plain")], body = "{}"))
    check plain.getJsonBodyResult().status == jbsNotJson

    let okReq = newRequest(makeNative("/x", headers = [("content-type", "application/json")], body = """{"ok":true}"""))
    let okResult = okReq.getJsonBodyResult()
    check okResult.status == jbsOk
    check okResult.body["ok"].getBool()

  test "releaseResponse clears pooled headers":
    setRequestResponsePoolingEnabled(true)
    let res = acquireResponse(nil)
    discard res.set("x-leak", "1")
    check res.headers.len == 1
    releaseResponse(res)
    let reused = acquireResponse(nil)
    check reused.headers.len == 0
    releaseResponse(reused)

  test "templatePairsHash distinguishes pair sets":
    check templatePairsHash([("a", "1")]) != templatePairsHash([("a", "2")])
    check templatePairsHash([("a", "1")]) == templatePairsHash([("a", "1")])
    check templatePairsHash(@[]) != 0'u64
