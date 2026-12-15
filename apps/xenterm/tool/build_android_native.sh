#!/usr/bin/env bash
# Cross-compile the Rust bridge for Android and stage the shared libraries where
# Gradle expects them (jniLibs/<abi>/libxenterm_bridge.so).
#
# The app links the core statically into one .so; the Flutter side opens it by
# name, so the file must be in the APK's native library directory.
#
# Usage:
#   apps/xenterm/tool/build_android_native.sh [--debug] [--abi arm64-v8a,armeabi-v7a,x86_64]
#
# Environment:
#   ANDROID_NDK_ROOT / ANDROID_NDK_HOME  NDK path (default: newest under
#                                        $ANDROID_SDK_ROOT/ndk or the version
#                                        Flutter pins)
#   ANDROID_SDK_ROOT                     Android SDK path (fallback lookup)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
PROFILE="release"
ABIS="arm64-v8a,armeabi-v7a,x86_64"
FLUTTER_NDK_VERSION="28.2.13676358"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) PROFILE="debug" ;;
    --release) PROFILE="release" ;;
    --abi) ABIS="$2"; shift ;;
    --abi=*) ABIS="${1#--abi=}" ;;
    -h|--help) sed -n '2,20p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

find_ndk() {
  if [[ -n "${ANDROID_NDK_ROOT:-}" && -d "$ANDROID_NDK_ROOT" ]]; then
    printf '%s' "$ANDROID_NDK_ROOT"; return
  fi
  if [[ -n "${ANDROID_NDK_HOME:-}" && -d "$ANDROID_NDK_HOME" ]]; then
    printf '%s' "$ANDROID_NDK_HOME"; return
  fi
  local sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
  [[ -n "$sdk" ]] || return 1
  if [[ -d "$sdk/ndk/$FLUTTER_NDK_VERSION" ]]; then
    printf '%s' "$sdk/ndk/$FLUTTER_NDK_VERSION"; return
  fi
  local newest
  newest="$(find "$sdk/ndk" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | sort -V | tail -n 1)"
  [[ -n "$newest" ]] && printf '%s' "$newest"
}

NDK="$(find_ndk || true)"
if [[ -z "$NDK" || ! -d "$NDK" ]]; then
  echo "error: Android NDK not found. Set ANDROID_NDK_ROOT or install ndk;$FLUTTER_NDK_VERSION via sdkmanager." >&2
  exit 1
fi
HOST_TAG="linux-x86_64"
[[ "$(uname -s)" == "Darwin" ]] && HOST_TAG="darwin-x86_64"
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG"
[[ -d "$TOOLCHAIN" ]] || { echo "error: NDK toolchain missing at $TOOLCHAIN" >&2; exit 1; }

export PATH="$TOOLCHAIN/bin:${PATH:-/usr/bin:/bin}"
export AR="$TOOLCHAIN/bin/llvm-ar"
export RANLIB="$TOOLCHAIN/bin/llvm-ranlib"

# Rust triple, the matching clang driver and the jniLibs ABI directory.
triple_for_abi() {
  case "$1" in
    arm64-v8a)   printf 'aarch64-linux-android' ;;
    armeabi-v7a) printf 'armv7-linux-androideabi' ;;
    x86_64)      printf 'x86_64-linux-android' ;;
    x86)         printf 'i686-linux-android' ;;
    *) echo "unsupported ABI: $1" >&2; return 1 ;;
  esac
}
clang_for_abi() {
  case "$1" in
    arm64-v8a)   printf '%s' "$TOOLCHAIN/bin/aarch64-linux-android24-clang" ;;
    armeabi-v7a) printf '%s' "$TOOLCHAIN/bin/armv7a-linux-androideabi24-clang" ;;
    x86_64)      printf '%s' "$TOOLCHAIN/bin/x86_64-linux-android24-clang" ;;
    x86)         printf '%s' "$TOOLCHAIN/bin/i686-linux-android24-clang" ;;
  esac
}
sysroot_triple_for_abi() {
  case "$1" in
    arm64-v8a)   printf 'aarch64-linux-android' ;;
    armeabi-v7a) printf 'arm-linux-androideabi' ;;
    x86_64)      printf 'x86_64-linux-android' ;;
    x86)         printf 'i686-linux-android' ;;
    *) echo "unsupported ABI: $1" >&2; return 1 ;;
  esac
}
upper_for_triple() { printf '%s' "$1" | tr 'a-z-' 'A-Z_'; }

# Copies every shared library the bridge needs that Android does not provide.
#
# The Rust bridge includes C++ code (simdutf, pulled in by rio-vt's terminal
# parser) and NDK clang links that against the shared C++ runtime by default.
# Android does not ship libc++_shared.so, so an APK missing it fails at
# dlopen with "library "libc++_shared.so" not found". System libraries are
# left to the platform; anything else must come from the NDK sysroot and be
# packaged beside the bridge, or the build fails here instead of on a phone.
stage_needed_libs() {
  local so="$1" abi="$2" dest="$3"
  local sysroot_lib="$TOOLCHAIN/sysroot/usr/lib/$(sysroot_triple_for_abi "$abi")"
  local readelf="$TOOLCHAIN/bin/llvm-readelf"
  local needed lib
  needed="$("$readelf" -d "$so" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')"
  for lib in $needed; do
    case "$lib" in
      libc.so|libm.so|libdl.so|liblog.so|libandroid.so|libz.so|libnativewindow.so|libEGL.so|libGLESv2.so|libvulkan.so|libOpenSLES.so)
        continue
        ;;
    esac
    if [[ -f "$dest/$lib" ]]; then
      continue
    fi
    if [[ -f "$sysroot_lib/$lib" ]]; then
      cp "$sysroot_lib/$lib" "$dest/$lib"
      echo "    packaged $lib from the NDK sysroot"
    else
      echo "error: $so needs $lib, which is neither a platform library nor in $sysroot_lib" >&2
      exit 1
    fi
  done
}

cd "$REPO_ROOT"
# Gradle may point CARGO_TARGET_DIR at the app's own build directory.
TARGET_DIR="${CARGO_TARGET_DIR:-$REPO_ROOT/target}"
for abi in ${ABIS//,/ }; do
  triple="$(triple_for_abi "$abi")" || exit 1
  clang="$(clang_for_abi "$abi")"
  [[ -x "$clang" ]] || { echo "error: missing NDK clang for $abi: $clang" >&2; exit 1; }
  cxx="${clang}++"
  key="$(upper_for_triple "$triple")"
  # cc-rs looks the compiler up per target, so the host build scripts keep
  # using the host compiler.
  export "CC_${triple//-/_}=$clang"
  export "CXX_${triple//-/_}=$cxx"
  export "AR_${triple//-/_}=$AR"
  export "CARGO_TARGET_${key}_LINKER=$clang"
  echo "==> cargo build $PROFILE for $abi ($triple)"
  cargo_args=(build --locked -p xenterm-bridge --no-default-features --target "$triple")
  [[ "$PROFILE" == "release" ]] && cargo_args+=(--release)
  cargo "${cargo_args[@]}"
  dest="$REPO_ROOT/apps/xenterm/android/app/src/main/jniLibs/$abi"
  # Start clean so a library staged by an older build (or a previous NDK)
  # never lingers in the APK.
  rm -rf "$dest"
  mkdir -p "$dest"
  cp "$TARGET_DIR/$triple/$PROFILE/libxenterm_bridge.so" "$dest/libxenterm_bridge.so"
  stage_needed_libs "$dest/libxenterm_bridge.so" "$abi" "$dest"
  echo "    staged $dest/libxenterm_bridge.so (+ runtime libraries)"
done
