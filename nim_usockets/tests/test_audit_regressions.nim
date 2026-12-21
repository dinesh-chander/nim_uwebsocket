import std/[unittest, os, strutils]

include ../src/nim_usockets/http

suite "audit: body spill helpers report write success":
  test "spillStringToFile returns true and writes contents":
    let dir = getTempDir() / "nim_audit_spill"
    createDir(dir)
    defer: removeDir(dir)
    var outPath = ""
    check spillStringToFile("hello-spill", dir, outPath)
    check outPath.len > 0
    check fileExists(outPath)
    check readFile(outPath) == "hello-spill"

  test "spillBodySliceToFile returns true and writes only the slice":
    let dir = getTempDir() / "nim_audit_spill_slice"
    createDir(dir)
    defer: removeDir(dir)
    let data: array[10, byte] = [0'u8, 1, 2, 3, 4, 5, 6, 7, 8, 9]
    var outPath = ""
    check spillBodySliceToFile(data, 2, 6, dir, outPath)
    check outPath.len > 0
    check readFile(outPath) == "\x02\x03\x04\x05"

  test "empty spill requests still return false":
    let dir = getTempDir() / "nim_audit_spill_empty"
    var outPath = ""
    check not spillStringToFile("", dir, outPath)
    let data: array[4, byte] = [1'u8, 2, 3, 4]
    check not spillBodySliceToFile(data, 2, 2, dir, outPath)

suite "audit: releaseHttpResponse resets capture forwarding state":
  test "captureForward and captureBypassCache are cleared on release":
    var res: HttpResponse
    new(res)
    res.retainCount = 1
    var forward: HttpResponse
    new(forward)
    res.captureForward = forward
    res.captureBypassCache = true
    releaseHttpResponse(res)
    check res.captureForward == nil
    check not res.captureBypassCache

suite "audit: decompressWsPayload output limit":
  test "inflated payload beyond maxOutputBytes is rejected":
    let original = repeat("hello world ", 1000)
    let compressed = compressWsPayload(original)
    check compressed.ok
    let inflated = decompressWsPayload(compressed.compressed, 100)
    check not inflated.ok
    check inflated.tooLarge

suite "audit: permessage-deflate has no context takeover":
  test "each message compresses independently with a fresh compressor":
    let first = repeat("alpha ", 100)
    let second = repeat("beta ", 100)
    let c1 = compressWsPayload(first)
    let c2 = compressWsPayload(second)
    check c1.ok and c2.ok
    # Second message must decode with a fresh inflater (no shared dictionary).
    let d1 = decompressWsPayload(c1.compressed, first.len * 2)
    let d2 = decompressWsPayload(c2.compressed, second.len * 2)
    check d1.ok and d1.plain == first
    check d2.ok and d2.plain == second
    # Re-compressing the same payload after other messages is deterministic.
    let c1Again = compressWsPayload(first)
    check c1Again.ok
    check c1Again.compressed == c1.compressed
