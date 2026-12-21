## SIMD string primitives for the pure-Nim `fast_map` / `fast_set` helpers.
##
## `simdStrEquals` compares two byte ranges for equality using nimsimd SSE2
## intrinsics (16-byte compare + movemask) on amd64 and NEON intrinsics on
## arm64, with a portable 64-bit/byte fallback elsewhere. It is a drop-in
## replacement for `equalMem` on the key-comparison hot paths of the
## Swiss-table maps and sets: identical semantics (true iff the first `n`
## bytes match). SSE2 is only selected for amd64, where it is baseline;
## 32-bit x86 is not guaranteed SSE2 and uses the portable path.
##
## Measured tradeoff (release, see benchmark/bench_simd_str.nim): on the
## common short-key case (<=16 bytes) the single SSE2 lane beats the glibc
## `memcmp` call overhead (~1.4x); on long exact-match keys the already
## SIMD-tuned libc `memcmp` is faster, but that path is only reached on a
## hash+len collision with a long key, which is rare for this stack.
##
## The SIMD paths are compiled in under the same target gates as the SWAR
## group probes (`swarUseSse2` / `swarUseNeon`) and can be forced off with
## `nimSimdStrPortable`.

import ./swar_group

const
  simdStrUseSse2* = swarUseSse2 and not defined(nimSimdStrPortable)
    ## True when the SSE2 string primitives are compiled in; define
    ## `nimSimdStrPortable` to force the portable 64-bit path.
  simdStrUseNeon* = swarUseNeon and not defined(nimSimdStrPortable)
    ## True when the NEON string primitives are compiled in.
  simdStrUseSimd* = simdStrUseSse2 or simdStrUseNeon
    ## True when any SIMD string primitive is compiled in.
  simdStrUseAvx2* = simdStrUseSse2
    ## True when the runtime-dispatched AVX2 long-key path is compiled in
    ## (amd64 gcc/clang only); selected only for `n > 16` and only when
    ## the CPU reports AVX2 support, else the SSE2 path runs.

when simdStrUseSse2:
  import nimsimd/sse2

when simdStrUseNeon:
  import nimsimd/neon

when simdStrUseAvx2:
  # AVX2 long-key kernel (n > 16 only). nimsimd `avx2` intrinsics are
  # plain `importc` calls with no target attribute, so they only compile
  # when the whole TU is built with -mavx2; the kernel therefore lives
  # in an `{.emit.}` C function carrying `target("avx2")` and is reached
  # only through a dispatcher that checks `__builtin_cpu_supports` at
  # runtime (same pattern as `ws_unmask_simd.h` / `http.nim`). The SSE2
  # remainder and tail are x86-64 baseline, so they run unconditionally.
  {.emit: """
  #include <immintrin.h>
  #include <cpuid.h>
  #include <stdint.h>
  #include <string.h>

  /* Non-static and self-contained (32-byte lanes, SSE2 remainder, tail)
   * so the whole compare inlines into one target-attribute function;
   * a dispatcher wrapper would force a second, non-inlinable call. */
  __attribute__((target("avx2")))
  int simd_str_equals_avx2(const unsigned char *a, const unsigned char *b, int n) {
    int i = 0;
    while (i + 32 <= n) {
      __m256i va = _mm256_loadu_si256((const __m256i *)(a + i));
      __m256i vb = _mm256_loadu_si256((const __m256i *)(b + i));
      if (_mm256_movemask_epi8(_mm256_cmpeq_epi8(va, vb)) != -1) return 0;
      i += 32;
    }
    while (i + 16 <= n) {
      __m128i va = _mm_loadu_si128((const __m128i *)(a + i));
      __m128i vb = _mm_loadu_si128((const __m128i *)(b + i));
      if (_mm_movemask_epi8(_mm_cmpeq_epi8(va, vb)) != 0xFFFF) return 0;
      i += 16;
    }
    while (i + 8 <= n) {
      uint64_t wa, wb;
      memcpy(&wa, a + i, 8);
      memcpy(&wb, b + i, 8);
      if (wa != wb) return 0;
      i += 8;
    }
    while (i < n) {
      if (a[i] != b[i]) return 0;
      i++;
    }
    return 1;
  }

  /* __builtin_cpu_supports("avx2") checks CPUID AVX2/OSXSAVE and XCR0,
   * but verify OS YMM state explicitly with xgetbv so the kernel is
   * never reached on a host that only enables AVX in CPUID. */
  static int simd_str_detect_avx2(void) {
    if (!__builtin_cpu_supports("avx2")) return 0;
    unsigned int eax, ebx, ecx, edx;
    unsigned int sig = 0;
    if (!__get_cpuid_max(0, &sig) || !__get_cpuid(1, &eax, &ebx, &ecx, &edx)) return 0;
    if (!(edx & bit_OSXSAVE)) return 0;
    unsigned int xcr0_lo, xcr0_hi;
    __asm__ volatile("xgetbv" : "=a"(xcr0_lo), "=d"(xcr0_hi) : "c"(0));
    return ((xcr0_lo & 0x6u) == 0x6u) ? 1 : 0;
  }

  int simd_str_has_avx2(void) {
    /* Atomically cached: first-call threads may each probe, but the
     * store/load are ordered so no thread observes a stale -1 after
     * another publishes the result, and the cache removes a cpuid
     * probe from every long-key compare. */
    static int has_avx2 = -1;
    int cached = __atomic_load_n(&has_avx2, __ATOMIC_ACQUIRE);
    if (cached >= 0) return cached;
    int detected = simd_str_detect_avx2();
    __atomic_store_n(&has_avx2, detected, __ATOMIC_RELEASE);
    return detected;
  }
  """.}
  # Non-inline on purpose: the `{.emit.}` kernel above is emitted only
  # into this module's TU, so callers in other TUs (where `simdStrEquals`
  # is inlined) must call these one external functions, not the C helpers.
  ## True when the CPU and OS support AVX2 (checked atomically on first use).
  proc simdStrHasAvx2*(): bool =
    {.emit: [result, " = simd_str_has_avx2() != 0;"].}
  proc simdStrEqualsLong(a, b: pointer, n: int): cint =
    {.emit: [result, " = simd_str_equals_avx2(", a, ", ", b, ", ", n, ");"].}

## Portable 64-bit + byte fallback: compare `n` bytes at `a` against `n`
## bytes at `b`, returning true only when all bytes are equal.
proc simdStrEqualsPortable*(a, b: pointer, n: int): bool {.inline.} =
  if n <= 0:
    return true
  let pa = cast[ptr UncheckedArray[uint8]](a)
  let pb = cast[ptr UncheckedArray[uint8]](b)
  var i = 0
  let full8 = (n shr 3) shl 3
  while i < full8:
    var wa, wb: uint64
    copyMem(addr wa, addr pa[i], 8)
    copyMem(addr wb, addr pb[i], 8)
    if wa != wb:
      return false
    i += 8
  while i < n:
    if pa[i] != pb[i]:
      return false
    inc i
  true

when simdStrUseSse2:
  ## SSE2 compare: 16-byte lanes via `_mm_cmpeq_epi8` + `_mm_movemask_epi8`,
  ## then a 64-bit/byte tail. Early-exits on the first mismatching lane.
  proc simdStrEqualsSse2(a, b: pointer, n: int): bool {.inline.} =
    if n <= 0:
      return true
    let pa = cast[ptr UncheckedArray[uint8]](a)
    let pb = cast[ptr UncheckedArray[uint8]](b)
    var i = 0
    let full16 = (n shr 4) shl 4
    while i < full16:
      let va = mm_loadu_si128(addr pa[i])
      let vb = mm_loadu_si128(addr pb[i])
      if mm_movemask_epi8(mm_cmpeq_epi8(va, vb)) != 0xFFFF'i32:
        return false
      i += 16
    let full8 = (n shr 3) shl 3
    while i < full8:
      var wa, wb: uint64
      copyMem(addr wa, addr pa[i], 8)
      copyMem(addr wb, addr pb[i], 8)
      if wa != wb:
        return false
      i += 8
    while i < n:
      if pa[i] != pb[i]:
        return false
      inc i
    true

when simdStrUseNeon:
  ## NEON compare: 16-byte lanes via `vceqq_u8`; a lane matches only when
  ## every byte compares equal (minimum lane byte is 0xFF), then a
  ## 64-bit/byte tail. Early-exits on the first mismatching lane.
  proc simdStrEqualsNeon(a, b: pointer, n: int): bool {.inline.} =
    if n <= 0:
      return true
    let pa = cast[ptr UncheckedArray[uint8]](a)
    let pb = cast[ptr UncheckedArray[uint8]](b)
    var i = 0
    let full16 = (n shr 4) shl 4
    while i < full16:
      if vminvq_u8(vceqq_u8(vld1q_u8(addr pa[i]), vld1q_u8(addr pb[i]))) != 0xFF'u8:
        return false
      i += 16
    let full8 = (n shr 3) shl 3
    while i < full8:
      var wa, wb: uint64
      copyMem(addr wa, addr pa[i], 8)
      copyMem(addr wb, addr pb[i], 8)
      if wa != wb:
        return false
      i += 8
    while i < n:
      if pa[i] != pb[i]:
        return false
      inc i
    true

## Returns true iff the `n` bytes at `a` are byte-for-byte equal to the `n`
## bytes at `b`. `n` must be non-negative and both pointers must address at
## least `n` readable bytes (or `n == 0`).
proc simdStrEquals*(a, b: pointer, n: int): bool {.inline.} =
  when simdStrUseAvx2:
    if n > 16 and simdStrHasAvx2():
      return simdStrEqualsLong(a, b, n) != 0
    simdStrEqualsSse2(a, b, n)
  elif simdStrUseSse2:
    simdStrEqualsSse2(a, b, n)
  elif simdStrUseNeon:
    simdStrEqualsNeon(a, b, n)
  else:
    simdStrEqualsPortable(a, b, n)
