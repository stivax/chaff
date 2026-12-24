#!/usr/bin/env bash
# Build libsodium from source, per ABI, for the APK.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tool/libsodium-version.sh
source "$ROOT/tool/libsodium-version.sh"
ABIS="${ABIS:-arm64-v8a x86_64}"

WORK="$ROOT/.build/libsodium"
OUT="$ROOT/android/app/src/main/jniLibs"

: "${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME}"

mkdir -p "$WORK" && cd "$WORK"
TARBALL="libsodium-$VERSION.tar.gz"

if [ ! -f "$TARBALL" ]; then
  curl -fsSL -o "$TARBALL" "https://download.libsodium.org/libsodium/releases/$TARBALL"
fi

# Verify before unpacking. An unpinned dependency is not a dependency, it is a
# door: this .so contains every cryptographic primitive in the product.
echo "$SHA256  $TARBALL" | shasum -a 256 -c - || {
  echo "CHECKSUM MISMATCH — refusing to build" >&2
  echo "actual: $(shasum -a 256 "$TARBALL" | cut -d' ' -f1)" >&2
  exit 1
}

[ -d "libsodium-$VERSION" ] || tar xzf "$TARBALL"

for abi in $ABIS; do
  case "$abi" in
    arm64-v8a)   script=android-armv8-a.sh ; pattern="libsodium-android-armv8-a*" ;;
    x86_64)      script=android-x86_64.sh  ; pattern="libsodium-android-westmere*" ;;
    armeabi-v7a) script=android-armv7-a.sh ; pattern="libsodium-android-armv7-a*" ;;
    *) echo "unknown ABI $abi" >&2 ; exit 1 ;;
  esac

  ( cd "libsodium-$VERSION" && LIBSODIUM_FULL_BUILD=1 "./dist-build/$script" )

  # The output directory name is NOT guessed: libsodium appends a suffix that
  # varies by ABI and by build flags, and guessing it produced a silent
  # half-build the first time this script ran.
  built="$(find "libsodium-$VERSION" -maxdepth 1 -type d -name "$pattern" | head -1)"
  [ -n "$built" ] || { echo "no output directory matching $pattern" >&2; exit 1; }
  [ -f "$built/lib/libsodium.so" ] || { echo "no libsodium.so in $built" >&2; exit 1; }

  mkdir -p "$OUT/$abi"
  cp "$built/lib/libsodium.so" "$OUT/$abi/libsodium.so"
  echo "built $abi -> $OUT/$abi/libsodium.so   (from $(basename "$built"))"
done

echo
echo "Output hashes — compare these across builds:"
for abi in $ABIS; do
  echo "  $abi  $(shasum -a 256 "$OUT/$abi/libsodium.so" | cut -d' ' -f1)"
done

echo
echo "Sanity check — the .so must import mlock from libc; if it does not, the"
echo "sodium_mlock stub branch was compiled and the memory-lock check is meaningless."
echo "Fix: reconfigure with ac_cv_func_mlock=yes ac_cv_func_munlock=yes."
# The check fails the build, and finds its own tool.
NM="$(ls "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/llvm-nm 2>/dev/null | head -1 || true)"
[ -x "$NM" ] || { echo "no llvm-nm under $ANDROID_NDK_HOME — cannot check mlock" >&2; exit 1; }
missing=0
for abi in $ABIS; do
  if "$NM" -D --undefined-only "$OUT/$abi/libsodium.so" | grep -q "mlock@LIBC"; then
    echo "  $abi: mlock imported — ok"
  else
    echo "  $abi: NO mlock import — fix:" >&2
    echo "    ac_cv_func_mlock=yes ac_cv_func_munlock=yes ./configure ..." >&2
    missing=1
  fi
done
[ "$missing" -eq 0 ] || exit 1
