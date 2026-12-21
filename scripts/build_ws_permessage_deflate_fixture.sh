#!/usr/bin/env bash
# Build the permessage-deflate live-server fixture used by
# nim_usockets/tests/test_ws_permessage_deflate_integration.nim.
# The test no longer compiles the fixture itself; run this (or
# `make ws-permessage-deflate-fixture`) before running that test.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# macOS GCD builds of uSockets need CoreFoundation at link time; Linux needs
# pthread/dl. uSockets.a is packed with llvm-ar as clang LTO bitcode, so the
# link needs --cc:clang and -flto (mirrors harness/common.sh).
if [[ "$(uname -s)" == "Darwin" ]]; then
  LINK_FLAGS='--passL:"-flto" --passL:"nim_usockets/usockets/uSockets.a -framework CoreFoundation"'
else
  LINK_FLAGS='--passL:"-flto" --passL:"nim_usockets/usockets/uSockets.a -lpthread -ldl"'
fi

# shellcheck disable=SC2086
eval nim c -d:release --cc:clang \
  --path:nim_utils/src --path:nim_usockets/src \
  --path:vendor/zippy/src --path:vendor/checksums --path:vendor/nimsimd/src \
  $LINK_FLAGS \
  -o:"$ROOT/nim_express/tests/ws_permessage_deflate_integration_server" \
  nim_express/tests/ws_permessage_deflate_integration_server.nim
