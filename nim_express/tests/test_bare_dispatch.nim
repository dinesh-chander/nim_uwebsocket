## Regression tests for the production bare static dispatch path in
## `setupHandlers`: a static sync route with no middleware, hooks, or
## advices runs bare, but a stalling handler still yields 500, and any
## middleware/hook registration disables the bypass.
import std/[asyncdispatch, strutils, unittest]
import ../src/nim_express/app

proc newMockHttpResponse(): HttpResponse =
  new(result)
  result.socket = nil
  result.ssl = 0
  result.statusCode = Http200
  result.statusCodeInt = 200
  result.requestMethod = hmGet
  result.requestIsHttp11 = true
  result.autoEnd = false
  result.connectionClose = false
  result.headersInited = false
  result.bodySent = false
  result.headersSent = false
  result.chunkedStarted = false
  result.chunkedFinished = false
  result.headers = newFastMap[string]()
  discard result.headers.reserve(8)
  result.capturedHeader = ""
  result.capturedBody = ""
  result.capturedRaw = ""

proc newMockHttpRequest(pathVal: string, methodKind: HttpMethod = hmGet): HttpRequest =
  new(result)
  result.path = pathVal
  result.queryStringRaw = ""
  result.httpVersion = "1.1"
  result.httpMajor = 1
  result.httpMinor = 1
  result.body = ""
  result.remoteIp = "127.0.0.1"
  result.methodKind = methodKind
  result.connectionClose = false
  result.headersDeferred = false
  result.bodyInFile = false
  result.bodyFilePath = ""
  result.bodyFileRoot = ""
  result.headers = newFastMap[string]()
  discard result.headers.reserve(16)
  result.query = newFastMap[string]()
  discard result.query.reserve(8)

proc dispatch(app: ExpressApp, path: string): HttpResponse =
  app.setupHandlersForTest()
  let nativeReq = newMockHttpRequest(path)
  result = newMockHttpResponse()
  app.server.handler(nativeReq, result)

suite "Bare static dispatch":
  test "static sync route works bare":
    let app = newExpressApp()
    app.get "/hello", proc(req: Request, res: Response) =
      res.send("hello bare")
    let nativeRes = dispatch(app, "/hello")
    check nativeRes.capturedBody.contains("hello bare")
    check not nativeRes.capturedHeader.contains("500")

  test "bare stalling handler yields 500, not a hang":
    let app = newExpressApp()
    app.get "/stall", proc(req: Request, res: Response) =
      discard
    let nativeRes = dispatch(app, "/stall")
    check nativeRes.capturedHeader.contains("500 Internal Server Error")
    check nativeRes.capturedBody.contains("Internal Server Error")

  test "dynamic route still dispatches with params":
    let app = newExpressApp()
    app.get "/users/:id", proc(req: Request, res: Response) =
      res.send("user:" & req.params.get("id", "missing"))
    let nativeRes = dispatch(app, "/users/42")
    check nativeRes.capturedBody.contains("user:42")

  test "route-level sync middleware runs and disables bare path":
    var ran = false
    let syncMw: SyncNextMiddleware = proc(req: Request, res: Response, next: proc() {.closure.}) {.closure.} =
      ran = true
      req.locals["route_mw"] = "yes"
      next()
    let app = newExpressApp()
    app.get "/route-mw", proc(req: Request, res: Response) =
      res.send("mw:" & req.locals.getOrDefault("route_mw", "no"))
    app.router.getRoutes[0].syncMiddlewares.add(syncMw)
    let nativeRes = dispatch(app, "/route-mw")
    check ran
    check nativeRes.capturedBody.contains("mw:yes")

  test "path-scoped sync middleware runs and disables bare path":
    var ran = false
    let syncMw: SyncNextMiddleware = proc(req: Request, res: Response, next: proc() {.closure.}) {.closure.} =
      ran = true
      next()
    let app = newExpressApp()
    app.use("/scoped", syncMw)
    app.get "/scoped/data", proc(req: Request, res: Response) =
      res.send("scoped")
    discard dispatch(app, "/scoped/data")
    # Path-scoped middleware is async-converted, so the native handler
    # hands off asynchronously; `ran` proves the bare bypass was disabled.
    check ran

  test "global useSync middleware runs":
    var ran = false
    let syncMw: SyncNextMiddleware = proc(req: Request, res: Response, next: proc() {.closure.}) {.closure.} =
      ran = true
      next()
    let app = newExpressApp()
    app.useSync(syncMw)
    app.get "/global-sync", proc(req: Request, res: Response) =
      res.send("global-sync")
    let nativeRes = dispatch(app, "/global-sync")
    check ran
    check nativeRes.capturedBody.contains("global-sync")

  test "global async use middleware runs":
    var ran = false
    let mw: AsyncMiddleware = proc(req: Request, res: Response, next: NextProc): Future[void] {.async.} =
      ran = true
      await next()
    let app = newExpressApp()
    app.use(mw)
    app.get "/global-async", proc(req: Request, res: Response) =
      res.send("global-async")
    discard dispatch(app, "/global-async")
    # Async handoff is asynchronous; `ran` proves the bare bypass was disabled.
    check ran

  test "error hook registration disables bare path for raising handlers":
    var messages: seq[string] = @[]
    let app = newExpressApp()
    app.onErrorHook(proc(message: string) =
      messages.add(message)
    )
    app.get "/boom", proc(req: Request, res: Response) =
      raise newException(ValueError, "kaboom")
    let nativeRes = dispatch(app, "/boom")
    check nativeRes.capturedHeader.contains("500 Internal Server Error")
    check messages.join("\n").contains("sync_inline_handler")

  test "request-start hook registration disables bare path":
    var hookCalled = false
    let app = newExpressApp()
    app.onRequestStartHook(proc(req: Request) =
      hookCalled = true
    )
    app.get "/hooked", proc(req: Request, res: Response) =
      res.send("hooked")
    let nativeRes = dispatch(app, "/hooked")
    check hookCalled
    check nativeRes.capturedBody.contains("hooked")
