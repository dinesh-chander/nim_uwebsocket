#!/usr/bin/env bash
# Manual / CI harness for the opt-in io_uring BATCH_WAIT=1 path
# (`LIBUS_IO_URING_BATCH_WAIT`, default 0 = legacy submit_and_wait(1)).
#
# Rebuilds uSockets.a with IOURING_BATCH_WAIT=1, verifies the build stamp
# records it, then runs the live io_uring close-delivery test (HTTP +
# WebSocket close frames through the real event loop, exercising the
# non-blocking submit / return-0 branch whenever the CQ is non-empty).
# On exit it rebuilds the default epoll archive so the worktree is not
# left on a non-default backend.
#
# Linux only; requires clang and liburing headers. Exit 0 only when the
# BATCH_WAIT=1 build and the smoke test pass.
set -eu

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

if [ "$(uname -s)" != "Linux" ]; then
  echo "check_iouring_batch_wait: Linux only (io_uring backend)" >&2
  exit 2
fi
if [ ! -r /usr/include/liburing.h ] && ! pkg-config --exists liburing 2>/dev/null; then
  echo "check_iouring_batch_wait: liburing headers missing (install liburing-dev)" >&2
  exit 2
fi

restore_default() {
  echo "check_iouring_batch_wait: restoring default epoll uSockets.a" >&2
  make usockets USOCKETS_BACKEND=epoll IOURING_BATCH_WAIT=0 >/dev/null 2>&1 || true
}
trap restore_default EXIT

echo "check_iouring_batch_wait: building io_uring with IOURING_BATCH_WAIT=1"
make usockets USOCKETS_BACKEND=io_uring IOURING_BATCH_WAIT=1
grep -q -- '-DLIBUS_IO_URING_BATCH_WAIT=1' nim_usockets/usockets/.uSockets.backend \
  || { echo "check_iouring_batch_wait: build stamp does not record BATCH_WAIT=1" >&2; exit 1; }

CACHE_DIR="${HARNESS_CACHE_ROOT:-/tmp/nim_harness_tests}/iouring_batch_wait"
mkdir -p "$CACHE_DIR"
echo "check_iouring_batch_wait: running live close-delivery test under BATCH_WAIT=1"
nim c --run --nimcache:"$CACHE_DIR/nimcache" --cc:clang --passL:"-flto" \
  -d:nimUwebsocketsTest -d:LIBUS_USE_IO_URING \
  --path:"$ROOT_DIR/nim_utils/src" \
  --path:"$ROOT_DIR/nim_usockets/src" \
  --path:"$ROOT_DIR/nim_fasthttpclient/src" \
  --path:"$ROOT_DIR/nim_express/src" \
  --path:"$ROOT_DIR/vendor/zippy/src" \
  --path:"$ROOT_DIR/vendor/brotli/src" \
  --path:"$ROOT_DIR/vendor/nim_zstd" \
  --path:"$ROOT_DIR/vendor/nim_libdeflate_gzip/src" \
  --path:"$ROOT_DIR/vendor/malebolgia/src" \
  --path:"$ROOT_DIR/vendor/jsony/src" \
  --path:"$ROOT_DIR/vendor/checksums" \
  --path:"$ROOT_DIR/vendor/nimsimd/src" \
  -o:"$CACHE_DIR/test_io_uring_close_delivery" \
  "$ROOT_DIR/nim_usockets/tests/test_io_uring_close_delivery.nim"
echo "check_iouring_batch_wait: ok"
