import std/[deques, tables, times]
import nim_fasthttpclient/types
import nim_fasthttpclient/http2
import nim_fasthttpclient/connection_pool

var passed = 0
var failed = 0

template check(cond: bool, msg: string) =
  if cond:
    passed += 1
  else:
    failed += 1
    echo "FAIL: ", msg

# sendWindowUpdate for an unknown stream id must emit no frame.
var conn = initH2ClientConnection()
var buf = ""
conn.sendWindowUpdate(999, 100, buf)
check(buf.len == 0, "sendWindowUpdate unknown stream emits nothing")
check(conn.localWindow == 65535'i32, "sendWindowUpdate unknown stream leaves window untouched")
echo "h2 sendWindowUpdate unknown stream: OK"

# Pool cleanup evicts closed connections even with pending callbacks.
var pool = initConnectionPool(maxPerHost = 4, idleTimeoutSec = 60.0)
let closedConn = cast[ptr PooledConnection](alloc0(sizeof(PooledConnection)))
closedConn[] = PooledConnection(
  host: "example.test", port: 443'u16, useSsl: true, state: csClosed,
  h2Streams: initTable[uint32, H2Stream](),
  pendingCallbacks: initDeque[ResponseCallback](),
)
closedConn.pendingCallbacks.addLast(proc(resp: HttpResponse, err: string) {.gcsafe.} = discard)
pool.addConnection(closedConn)
let openConn = cast[ptr PooledConnection](alloc0(sizeof(PooledConnection)))
openConn[] = PooledConnection(
  host: "example.test", port: 443'u16, useSsl: true, state: csOpen,
  lastUsed: epochTime(),
  h2Streams: initTable[uint32, H2Stream](),
  pendingCallbacks: initDeque[ResponseCallback](),
)
pool.addConnection(openConn)
let evicted = pool.cleanup()
check(evicted.len == 1 and evicted[0] == closedConn,
      "pool cleanup evicts closed conn with pending callbacks")
check(pool.countForHost("example.test", 443, true) == 1,
      "pool cleanup keeps open conn")
`=destroy`(closedConn[])
dealloc(closedConn)
`=destroy`(openConn[])
dealloc(openConn)
echo "pool cleanup closed with pending: OK"

echo ""
echo "passed=", passed, " failed=", failed
if failed > 0:
  quit 1
