#!/usr/bin/env bash
# Cross-compiles the Rust bridge as a static library for iOS and stages it at
# apps/xenterm/ios/Frameworks/libxenterm_bridge.a for the Xcode link step.
#
# iOS does not allow the dlopen of a bundled dylib that the desktop builds use,
# so the bridge is linked into Runner and Dart resolves it with
# DynamicLibrary.process().
#
# Usage:
#   apps/xenterm/tool/build_ios_native.sh [--sdk device|simulator] [--debug]
#
# Requires macOS with the Xcode command line tools (the only host that can
# build for Apple platforms).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SDK="device"
PROFILE="release"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sdk) SDK="$2"; shift ;;
    --sdk=*) SDK="${1#--sdk=}" ;;
    --debug) PROFILE="debug" ;;
    -h|--help) sed -n '2,17p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: iOS builds require macOS (Xcode toolchain)." >&2
  exit 1
fi

# An Xcode build phase does not always inherit the shell PATH that installed
# rustup, so add the standard locations before giving up.
if ! command -v cargo >/dev/null 2>&1; then
  export PATH="${HOME}/.cargo/bin:/usr/local/bin:/opt/homebrew/bin:${PATH}"
fi
command -v cargo >/dev/null 2>&1 || { echo "error: cargo not found; install Rust with rustup." >&2; exit 1; }

TARGET_DIR="${CARGO_TARGET_DIR:-$REPO_ROOT/target}"
OUT_DIR="$REPO_ROOT/apps/xenterm/ios/Frameworks"
mkdir -p "$OUT_DIR"

build_target() {
  local triple="$1"
  local args=(build --locked -p xenterm-bridge --no-default-features --target "$triple")
  [[ "$PROFILE" == "release" ]] && args+=(--release)
  echo "==> cargo ${args[*]}"
  cargo "${args[@]}"
}

case "$SDK" in
  device)
    build_target aarch64-apple-ios
    cp "$TARGET_DIR/aarch64-apple-ios/$PROFILE/libxenterm_bridge.a" "$OUT_DIR/libxenterm_bridge.a"
    ;;
  simulator)
    build_target aarch64-apple-ios-sim
    build_target x86_64-apple-ios
    xcrun lipo -create \
      "$TARGET_DIR/aarch64-apple-ios-sim/$PROFILE/libxenterm_bridge.a" \
      "$TARGET_DIR/x86_64-apple-ios/$PROFILE/libxenterm_bridge.a" \
      -output "$OUT_DIR/libxenterm_bridge.a"
    ;;
  *)
    echo "unknown --sdk value: $SDK (expected device or simulator)" >&2
    exit 2
    ;;
esac

echo "==> staged $OUT_DIR/libxenterm_bridge.a ($SDK, $PROFILE)"
