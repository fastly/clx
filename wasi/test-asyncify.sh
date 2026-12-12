#!/bin/bash
# Builds wasi/tests/asyncify_coroutines.lua with CORO=asyncify (EH=none) and runs it under wasmtime.
#   WASI_SDK_PATH=/path/to/wasi-sdk wasi/test-asyncify.sh      (needs binaryen's wasm-opt and wasmtime on PATH)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
: "${WASI_SDK_PATH:?set WASI_SDK_PATH to the wasi-sdk directory}"
for tool in wasm-opt wasmtime; do command -v "$tool" >/dev/null || { echo "$tool not found" >&2; exit 2; }; done
WORK="$(mktemp -d)"
trap 'find "$WORK" -depth -delete' EXIT
CORO=asyncify EH=none WASI_CACHE="${WASI_CACHE:-$WORK/cache}" "$ROOT/wasi/build.sh" "$ROOT/wasi/tests/asyncify_coroutines.lua" "$WORK/t.wasm" >/dev/null
OUT="$(wasmtime run "$WORK/t.wasm")"
echo "$OUT"
echo "$OUT" | grep -q '^done$' || { echo "FAIL: the script did not finish" >&2; exit 1; }
if echo "$OUT" | grep -q '^FAIL'; then echo "FAIL: some checks failed" >&2; exit 1; fi
n=$(echo "$OUT" | grep -c '^ok')
[ "$n" -ge 12 ] || { echo "FAIL: only $n checks ran" >&2; exit 1; }
echo "asyncify coroutines: $n checks ok"
