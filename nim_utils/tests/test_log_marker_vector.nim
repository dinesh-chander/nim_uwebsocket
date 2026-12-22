## Regression tests for the >= 16-byte vector path in `log_has_marker`
## (via the public logger): separator bytes 0x1D/0x1E/0x1F must be
## sanitized to '?' at every 16-byte lane boundary, and a long clean
## string must pass through untouched.
import std/[os, posix, strutils, unittest]
import ../src/nim_utils/async_logger

proc readFileContent(path: string): string =
  let fd = open(cstring(path), O_RDONLY)
  if fd < 0:
    return ""
  var buf: array[65536, char]
  while true:
    let n = read(fd, addr buf[0], sizeof(buf))
    if n <= 0:
      break
    for i in 0 ..< n:
      result.add buf[i]
  discard posix.close(fd)

proc logAndRead(msgs: seq[string]): string =
  let path = getTempDir() / ("nim_log_marker_" & $getCurrentProcessId() & ".log")
  discard unlink(cstring(path))
  var cfg = defaultConfig()
  cfg.format = lfText
  cfg.output = loFile
  cfg.filePath = path
  cfg.level = llTrace
  cfg.bufferSize = 256
  let logger = newAsyncLogger(cfg)
  for msg in msgs:
    logger.info(msg)
  logger.flush()
  logger.close()
  let content = readFileContent(path)
  discard unlink(cstring(path))
  content

suite "log marker vector path":
  test "markers at lane boundaries 15, 16, 17, 31, 32, 48 are sanitized":
    for marker in [char(0x1D), char(0x1E), char(0x1F)]:
      for pos in [15, 16, 17, 31, 32, 48]:
        let msg = repeat('a', pos) & marker & repeat('b', 64 - pos - 1)
        let expected = repeat('a', pos) & "?" & repeat('b', 64 - pos - 1)
        let content = logAndRead(@[msg])
        check content.contains(expected)
        check content.find(marker) < 0

  test "64-byte clean string passes through untouched":
    let msg = repeat('x', 64)
    let content = logAndRead(@[msg])
    check content.contains(msg)
    check content.find('?') < 0
