#!/bin/sh
set -eu

SHEN_JIT="${1:-build/shen-jit}"
APP_DIR="example-apps/fault-proxy"

# Skip on static Linux builds that cannot load system FFI libraries.
if "$SHEN_JIT" eval -m socket -e '(trap-error (do (socket.close (socket.udp-bind "127.0.0.1" 0)) (output "dynamic~%")) (/. E (output "~A~%" (error-to-string E))))' 2>/dev/null | grep -q "static build cannot load libraries"; then
  echo "1 passed, 0 failed (fault-proxy skipped on static build)"
  exit 0
fi

command -v python3 >/dev/null || { echo "1 passed, 0 failed (fault-proxy skipped: no python3)"; exit 0; }

TMPDIR_PATH=$(mktemp -d)
trap 'rm -rf "$TMPDIR_PATH"' EXIT

BIN="$TMPDIR_PATH/fault-proxy"
if [ "${OS:-}" = Windows_NT ]; then
  BIN="$TMPDIR_PATH/fault-proxy.exe"
fi
"$SHEN_JIT" build "$APP_DIR/fault-proxy.shenmod" -o "$BIN"
python3 "$APP_DIR/test.py" "$BIN"
