#!/bin/sh
# Builds Haven (../haven-go) for js/wasm into public/haven.wasm, and copies the matching Go runtime shim
# to src/haven/wasm_exec.js. Both are build outputs (gitignored); rerun after any haven-go change.
# HAVEN_WASM_PKG: the haven-go package with the wasm entry point (default ".").
# nethttpomithttp2 leaves net/http's bundled HTTP/2 out (~1.2 MB raw): every stream into the browser's Haven is
# HTTP/1.1 over a pipe, and no server here turns HTTP/2 on. nix/packages/web.nix builds with the same tags.
set -eu
cd "$(dirname "$0")/.."
out="$PWD"
pkg="${HAVEN_WASM_PKG:-.}"
(cd ../haven-go && GOOS=js GOARCH=wasm go build -tags nethttpomithttp2 -mod=mod -trimpath -ldflags="-s -w" -o "$out/public/haven.wasm" "$pkg")
root="$(go env GOROOT)"
shim="$root/lib/wasm/wasm_exec.js"
[ -f "$shim" ] || shim="$root/misc/wasm/wasm_exec.js"
cp "$shim" src/haven/wasm_exec.js
ls -l public/haven.wasm
