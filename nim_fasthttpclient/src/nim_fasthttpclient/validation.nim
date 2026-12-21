## Optional SIMD byte-set scans (nimsimd) for the validators below:
## full 16-byte chunks are tested vectorially and the scalar tail
## (fewer than 16 bytes) keeps the original per-byte predicate, so
## results are identical on every backend. Gates key off the target
## CPU, not hostCPU; i386 is excluded because SSE2 is not baseline.
const validationUseSse2* =
  defined(amd64) and
  (defined(gcc) or defined(clang)) and
  not defined(js) and not defined(nimValidationPortable) and not defined(vcc)

## True when the NEON validation scan is compiled in on arm64.
const validationUseNeon* =
  (defined(arm64) or defined(aarch64)) and
  (defined(gcc) or defined(clang)) and
  not defined(js) and not defined(nimValidationPortable)

when validationUseSse2:
  import nimsimd/sse2

when validationUseNeon:
  import nimsimd/neon

type
  BadByteKind = enum
    bkCrlfOrNul, bkNull, bkHeaderValue, bkPath, bkHostForbidden

proc simdHasBadByte(p: pointer, len: int, kind: BadByteKind): bool {.inline.} =
  # Scans only full 16-byte chunks of the `len` bytes at `p`; callers
  # scan the remaining tail scalarly. Returns true on the first chunk
  # containing a byte the corresponding predicate rejects.
  when validationUseSse2:
    var i = 0
    while i + 16 <= len:
      let v = mm_loadu_si128(cast[pointer](cast[uint](p) + uint(i)))
      var bad: M128i
      case kind
      of bkCrlfOrNul:
        bad = mm_or_si128(mm_or_si128(mm_cmpeq_epi8(v, mm_set1_epi8(13'u8)),
                                      mm_cmpeq_epi8(v, mm_set1_epi8(10'u8))),
                          mm_cmpeq_epi8(v, mm_set1_epi8(0'u8)))
      of bkNull:
        bad = mm_cmpeq_epi8(v, mm_set1_epi8(0'u8))
      of bkHeaderValue:
        # Bad iff b <= 0x1F except tab; 0x7F and bytes >= 0x80 are
        # valid here (unlike the server header-value table).
        let low = mm_cmpeq_epi8(mm_min_epu8(v, mm_set1_epi8(0x1F'u8)), v)
        bad = mm_andnot_si128(mm_cmpeq_epi8(v, mm_set1_epi8(9'u8)), low)
      of bkPath:
        # Bad iff b <= 0x20, b == 0x7F, or b == '#'.
        let low = mm_cmpeq_epi8(mm_min_epu8(v, mm_set1_epi8(0x20'u8)), v)
        bad = mm_or_si128(mm_or_si128(low, mm_cmpeq_epi8(v, mm_set1_epi8(0x7F'u8))),
                          mm_cmpeq_epi8(v, mm_set1_epi8(byte('#'))))
      of bkHostForbidden:
        # Bad iff b <= 0x20, b >= 0x7F, or one of / \ @ : [ ] ? #.
        let low = mm_cmpeq_epi8(mm_min_epu8(v, mm_set1_epi8(0x20'u8)), v)
        let high = mm_xor_si128(mm_cmpeq_epi8(mm_min_epu8(v, mm_set1_epi8(0x7E'u8)), v),
                                mm_set1_epi8(0xFF'u8))
        bad = mm_or_si128(low, high)
        for needle in [byte('/'), byte('\\'), byte('@'), byte(':'), byte('['),
                       byte(']'), byte('?'), byte('#')]:
          bad = mm_or_si128(bad, mm_cmpeq_epi8(v, mm_set1_epi8(needle)))
      if mm_movemask_epi8(bad) != 0:
        return true
      i += 16
    false
  elif validationUseNeon:
    var i = 0
    while i + 16 <= len:
      let v = vld1q_u8(cast[pointer](cast[uint](p) + uint(i)))
      var bad: uint8x16
      case kind
      of bkCrlfOrNul:
        bad = vorrq_u8(vorrq_u8(vceqq_u8(v, vdupq_n_u8(13'u8)),
                                vceqq_u8(v, vdupq_n_u8(10'u8))),
                       vceqq_u8(v, vdupq_n_u8(0'u8)))
      of bkNull:
        bad = vceqq_u8(v, vdupq_n_u8(0'u8))
      of bkHeaderValue:
        bad = vbicq_u8(vcltq_u8(v, vdupq_n_u8(0x20'u8)), vceqq_u8(v, vdupq_n_u8(9'u8)))
      of bkPath:
        bad = vorrq_u8(vorrq_u8(vcltq_u8(v, vdupq_n_u8(0x21'u8)),
                                vceqq_u8(v, vdupq_n_u8(0x7F'u8))),
                       vceqq_u8(v, vdupq_n_u8(byte('#'))))
      of bkHostForbidden:
        bad = vorrq_u8(vcltq_u8(v, vdupq_n_u8(0x21'u8)),
                       vmvnq_u8(vcltq_u8(v, vdupq_n_u8(0x7F'u8))))
        for needle in [byte('/'), byte('\\'), byte('@'), byte(':'), byte('['),
                       byte(']'), byte('?'), byte('#')]:
          bad = vorrq_u8(bad, vceqq_u8(v, vdupq_n_u8(needle)))
      if vmaxvq_u8(bad) != 0:
        return true
      i += 16
    false
  else:
    false

const MaxChunkSize* = 16 * 1024 * 1024
const MaxContentLengthVal* = 256 * 1024 * 1024
const MaxH2FrameSizeVal* = 16777215'u32
const MaxHeaderNameLen* = 256
const MaxHeaderValueLen* = 64 * 1024

## Returns true if the string contains a CR, LF, or NUL byte.
proc containsCRLF*(s: string): bool {.inline.} =
  when validationUseSse2 or validationUseNeon:
    if s.len >= 16 and simdHasBadByte(unsafeAddr s[0], s.len, bkCrlfOrNul):
      return true
    for i in (if s.len >= 16: (s.len div 16) * 16 else: 0) ..< s.len:
      if s[i] == '\r' or s[i] == '\n' or s[i] == '\0':
        return true
    false
  else:
    for c in s:
      if c == '\r' or c == '\n' or c == '\0':
        return true
    false

## Returns true if the string contains an embedded NUL byte.
proc containsNullByte*(s: string): bool {.inline.} =
  when validationUseSse2 or validationUseNeon:
    if s.len >= 16 and simdHasBadByte(unsafeAddr s[0], s.len, bkNull):
      return true
    for i in (if s.len >= 16: (s.len div 16) * 16 else: 0) ..< s.len:
      if s[i] == '\0':
        return true
    false
  else:
    for c in s:
      if c == '\0':
        return true
    false

proc isHeaderTokenChar(c: char): bool {.inline.} =
  (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
    (c >= '0' and c <= '9') or c == '!' or c == '#' or c == '$' or
    c == '%' or c == '&' or c == '\'' or c == '*' or c == '+' or
    c == '-' or c == '.' or c == '^' or c == '_' or c == '`' or
    c == '|' or c == '~'

## Returns true if the string is a valid HTTP header name token within the length limit.
proc isValidHeaderName*(name: string): bool {.inline.} =
  if name.len == 0 or name.len > MaxHeaderNameLen:
    return false
  for c in name:
    if not isHeaderTokenChar(c):
      return false
  true

## Returns true if the string is a safe HTTP header value with no CR, LF, or control bytes.
proc isValidHeaderValue*(value: string): bool {.inline.} =
  if value.len > MaxHeaderValueLen:
    return false
  when validationUseSse2 or validationUseNeon:
    if value.len >= 16 and simdHasBadByte(unsafeAddr value[0], value.len, bkHeaderValue):
      return false
    for i in (if value.len >= 16: (value.len div 16) * 16 else: 0) ..< value.len:
      let c = value[i]
      if c == '\r' or c == '\n' or c == '\0':
        return false
      if c < ' ' and c != '\t':
        return false
    true
  else:
    for c in value:
      if c == '\r' or c == '\n' or c == '\0':
        return false
      if c < ' ' and c != '\t':
        return false
    true

## Returns true if the string is a syntactically valid DNS host name.
proc isValidHost*(host: string): bool {.inline.} =
  if host.len == 0 or host.len > 253:
    return false
  # Fast reject pre-scan only: every byte in the forbidden set makes the
  # stateful parser below return false regardless of position, so a
  # vector hit is safe to reject early; a clean scan falls through to
  # the unchanged parser (label, hyphen and length rules stay scalar).
  when validationUseSse2 or validationUseNeon:
    if host.len >= 16 and simdHasBadByte(unsafeAddr host[0], host.len, bkHostForbidden):
      return false
  var labelLen = 0
  var lastWasDot = false
  var labelStart = true
  var lastChar = '\0'
  for c in host:
    if c == '\r' or c == '\n' or c == '\0' or c <= ' ' or c > '~':
      return false
    if c == '/' or c == '\\' or c == '@' or c == ':' or c == '[' or c == ']' or
       c == '?' or c == '#':
      return false
    if c == '.':
      if labelLen == 0 or lastChar == '-':
        return false
      labelLen = 0
      lastWasDot = true
      labelStart = true
      lastChar = c
      continue
    if not ((c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
            (c >= '0' and c <= '9') or c == '-'):
      return false
    inc labelLen
    if labelLen > 63:
      return false
    if labelStart and c == '-':
      return false
    labelStart = false
    lastWasDot = false
    lastChar = c
  if lastWasDot or lastChar == '-':
    return false
  true

## Returns true if the string is a safe origin-form HTTP path without control or fragment characters.
proc isValidPath*(path: string): bool {.inline.} =
  if path.len == 0 or path[0] != '/':
    return false
  when validationUseSse2 or validationUseNeon:
    if path.len >= 16 and simdHasBadByte(unsafeAddr path[0], path.len, bkPath):
      return false
    for i in (if path.len >= 16: (path.len div 16) * 16 else: 0) ..< path.len:
      if path[i] <= ' ' or path[i] == '\x7f' or path[i] == '#':
        return false
    true
  else:
    for c in path:
      if c <= ' ' or c == '\x7f' or c == '#':
        return false
    true

## Returns true if the scheme is http or https.
proc isValidUrlScheme*(scheme: string): bool {.inline.} =
  scheme == "http" or scheme == "https"

## Returns true if the port is within the valid TCP port range.
proc isValidPort*(port: uint16): bool {.inline.} =
  port >= 1 and port <= 65535

## Returns true if the code is a three-digit HTTP status code.
proc isValidStatusCode*(code: int): bool {.inline.} =
  code >= 100 and code <= 999

## Returns true if the stream id is a valid HTTP/2 stream identifier.
proc isValidH2StreamId*(id: uint32): bool {.inline.} =
  id >= 1 and id <= 2147483647'u32

## Returns true if the window size fits the HTTP/2 31-bit flow-control range.
proc isValidH2WindowSize*(size: int64): bool {.inline.} =
  size >= 0 and size <= 2147483647'i64

## Returns true if the payload length is valid for the WebSocket opcode, capping control frames at 125 bytes.
proc isValidWsPayloadLen*(opcode: int, len: int): bool {.inline.} =
  if opcode >= 8:
    return len <= 125
  true

## Returns true if the WebSocket opcode denotes a control frame.
proc isControlFrame*(opcode: int): bool {.inline.} =
  opcode >= 8

## Returns true if the chunk size is within the maximum allowed chunk size.
proc isValidChunkSize*(size: int): bool {.inline.} =
  size >= 0 and size <= MaxChunkSize

## Returns true if the content length is within the maximum allowed body size.
proc isValidContentLength*(cl: int): bool {.inline.} =
  cl >= 0 and cl <= MaxContentLengthVal

## Returns true if the body size is within the maximum allowed body size.
proc isValidBodySize*(size: int): bool {.inline.} =
  size >= 0 and size <= MaxContentLengthVal

## Returns true if the HTTP/2 frame size is within the allowed 16 KiB to 16 MiB range.
proc isValidH2FrameSize*(size: uint32): bool {.inline.} =
  size >= 16384'u32 and size <= MaxH2FrameSizeVal

## Returns a log-safe copy of the string with control bytes replaced and long input truncated.
proc sanitizeForLog*(s: string, maxLen: int = 128): string =
  let truncLen = min(s.len, maxLen)
  result = newStringOfCap(truncLen)
  for i in 0 ..< truncLen:
    let c = s[i]
    if ord(c) < 32 or ord(c) == 127:
      result.add '?'
    else:
      result.add c
  if s.len > maxLen:
    result.add "..."
