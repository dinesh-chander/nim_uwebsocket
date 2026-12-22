import std/unittest
include ../src/nim_usockets/http

suite "WebSocket keepalive stagger":
  test "defaults keep the legacy one-burst-per-tick sweep":
    let options = defaultServerOptions()
    check options.wsKeepaliveStaggerTicks == 0
    check wsKeepaliveBatchSize(100, options.wsKeepaliveStaggerTicks) == 100
    check wsKeepaliveTickIntervalMs(options.wsKeepaliveInterval, options.wsKeepaliveStaggerTicks) ==
      options.wsKeepaliveInterval

  test "batch size spreads one sweep evenly over stagger ticks":
    check wsKeepaliveBatchSize(0, 4) == 0
    check wsKeepaliveBatchSize(10, 1) == 10
    check wsKeepaliveBatchSize(10, 4) == 3
    check wsKeepaliveBatchSize(8, 4) == 2
    check wsKeepaliveBatchSize(9, 4) == 3
    check wsKeepaliveBatchSize(1, 30) == 1

  test "tick interval divides the keepalive interval by stagger ticks":
    check wsKeepaliveTickIntervalMs(0, 4) == 0
    check wsKeepaliveTickIntervalMs(30000, 1) == 30000
    check wsKeepaliveTickIntervalMs(30000, 4) == 7500
    check wsKeepaliveTickIntervalMs(30000, 30) == 1000
    check wsKeepaliveTickIntervalMs(3, 30) == 1

  test "coalesce frame normalization accepts only 8, 16, and 32":
    check normalizeWsWriteCoalesceMaxFrames(8, 1) == 8
    check normalizeWsWriteCoalesceMaxFrames(16, 1) == 16
    check normalizeWsWriteCoalesceMaxFrames(32, 1) == 32
    check normalizeWsWriteCoalesceMaxFrames(7, 1) == 1
    check normalizeWsWriteCoalesceMaxFrames(256, 1) == 1
    check normalizeWsWriteCoalesceMaxFrames(0, 1) == 1

  test "staggered ticks examine disjoint windows and cover every connection":
    let server = newHttpServer()
    server.options.wsKeepaliveStaggerTicks = 4
    for i in 0 ..< 10:
      server.websockets.add(WebSocket(isOpen: false, socket: nil))
    var cursors: seq[int] = @[]
    for tick in 0 ..< 4:
      runWsKeepalive(server)
      cursors.add(server.wsKeepaliveCursor)
    check cursors == @[3, 6, 9, 2]
    # A fifth tick starts a fresh sweep at the same window the first tick used.
    runWsKeepalive(server)
    check server.wsKeepaliveCursor == 5

  test "unstaggered tick examines every connection in one sweep":
    let server = newHttpServer()
    check server.options.wsKeepaliveStaggerTicks == 0
    for i in 0 ..< 10:
      server.websockets.add(WebSocket(isOpen: false, socket: nil))
    runWsKeepalive(server)
    check server.wsKeepaliveCursor == 0

  test "stagger setter clamps negative values to the legacy burst":
    let server = newHttpServer()
    server.setWsKeepaliveStagger(6)
    check server.options.wsKeepaliveStaggerTicks == 6
    server.setWsKeepaliveStagger(-1)
    check server.options.wsKeepaliveStaggerTicks == 0

  test "staggered tick pings only the batch window of open sockets":
    # Fake open sockets: distinct non-nil pointers, ping captured by the
    # test hook instead of a socket write. Closed entries in the window
    # are examined but not pinged.
    let server = newHttpServer()
    server.setWsKeepaliveStagger(4)  # batch = ceil(10 / 4) = 3
    var open: seq[WebSocket] = @[]
    for i in 0 ..< 10:
      let ws = WebSocket(isOpen: i mod 3 != 2,
        socket: cast[UsSocketPtr](cast[pointer](0x1000 + i * 16)), server: server)
      open.add(ws)
      server.websockets.add(ws)
    resetWsKeepalivePingCaptureForTest()
    testWsKeepalivePingCapture = true
    defer: resetWsKeepalivePingCaptureForTest()
    runWsKeepalive(server)
    check testWsKeepalivePinged == @[open[0], open[1]]  # open[2] closed, not pinged
    check server.wsKeepaliveCursor == 3
    runWsKeepalive(server)
    check testWsKeepalivePinged == @[open[0], open[1], open[3], open[4]]
    check server.wsKeepaliveCursor == 6

  test "swap-delete mid-batch does not skip the swapped-in socket":
    let server = newHttpServer()
    server.setWsKeepaliveStagger(2)  # batch = ceil(5 / 2) = 3
    var open: seq[WebSocket] = @[]
    for i in 0 ..< 5:
      let ws = WebSocket(isOpen: true,
        socket: cast[UsSocketPtr](cast[pointer](0x2000 + i * 16)), server: server)
      open.add(ws)
      server.websockets.add(ws)
    resetWsKeepalivePingCaptureForTest()
    testWsKeepalivePingCapture = true
    # Pinging the first socket removes it (swap-delete moves open[4]
    # into slot 0); the batch must still ping the swapped-in socket.
    testWsKeepalivePingHook = proc(ws: WebSocket) =
      if ws == open[0]: removeTrackedWebSocket(server, ws)
    defer: resetWsKeepalivePingCaptureForTest()
    runWsKeepalive(server)
    check testWsKeepalivePinged == @[open[0], open[4], open[1]]
    check server.websockets.len == 4
    check server.wsKeepaliveCursor == 2

  test "coalesce frame setter keeps the current limit for unsupported values":
    let server = newHttpServer()
    check server.options.wsWriteCoalesceMaxFrames == DefaultWsWriteCoalesceMaxFrames
    server.setWsWriteCoalesceMaxFrames(16)
    check server.options.wsWriteCoalesceMaxFrames == 16
    server.setWsWriteCoalesceMaxFrames(64)
    check server.options.wsWriteCoalesceMaxFrames == 16
