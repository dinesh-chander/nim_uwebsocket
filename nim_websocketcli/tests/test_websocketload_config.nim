import std/[unittest, strutils]

import ../websocketload
import nim_fasthttpclient/types
import nim_usockets/usockets

suite "websocketload stability config":
  test "loopback bind sources are deterministic and bounded":
    check loopbackBindIps(0).len == 0
    check loopbackBindIps(3) == @["127.0.0.2", "127.0.0.3", "127.0.0.4"]
    check loopbackBindIps(300).len == 253

  test "opcode parser accepts text and binary aliases":
    check parseOpcode("text") == woText
    check parseOpcode("txt") == woText
    check parseOpcode("") == woText
    check parseOpcode("binary") == woBinary
    check parseOpcode("bin") == woBinary

  test "static frame is one masked frame with the payload length":
    let frame = buildStaticFrame("hello", woText)
    check frame.len == 2 + 4 + 5
    check frame[0] == char(0x81)
    check frame[1] == char(0x80 or 5)
    let binary = buildStaticFrame(generateTestPayload(200), woBinary)
    check binary.len == 2 + 2 + 4 + 200
    check binary[0] == char(0x82)
    check binary[1] == char(0x80 or 126)

  test "static frame index shares one alpha frame and keeps realtime frames per slot":
    check staticFrameIndex(pkAlpha, 7, 1) == 0
    check staticFrameIndex(pkAlpha, 7, 0) == -1
    check staticFrameIndex(pkRealtime, 3, 10) == 3
    check staticFrameIndex(pkRealtime, 10, 10) == -1
    check staticFrameIndex(pkRealtime, -1, 10) == -1

  test "static frame rejects realtime and dynamic, allows alpha static":
    check staticFrameRejection(plmStatic, pkAlpha) == ""
    check staticFrameRejection(plmDynamic, pkAlpha).contains("--len static")
    check staticFrameRejection(plmStatic, pkRealtime).contains("realtime")
    check staticFrameRejection(plmDynamic, pkRealtime).len > 0

  test "sendPrebuiltFrame reports drops instead of counting them as sent":
    check not sendPrebuiltFrame(nil, "frame")
    let conn = newWsConnection()
    conn.state = csOpen
    conn.socket = cast[UsSocketPtr](cast[pointer](0x1000))
    check not sendPrebuiltFrame(conn, "")  # empty frame, no socket write
    # Over the static send-buffer limit: dropped before any socket write.
    check not sendPrebuiltFrame(conn, newString(16 * 1024 * 1024 + 1))
    # Pending send buffer that would overflow the limit: dropped, unchanged.
    conn.sendBuf = newString(16 * 1024 * 1024)
    conn.sendBufPos = 0
    check not sendPrebuiltFrame(conn, "x")
    check conn.sendBuf.len == 16 * 1024 * 1024

  test "worker distribution guard reports hottest thread":
    check worstThread0Load(1000, 8) == 125
    check worstThread0Load(1003, 8) == 128
    check worstThread0Load(1000, 0) == 1000
