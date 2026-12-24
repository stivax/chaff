#!/usr/bin/env bash
# Build libsodium from source for the CI/dev host itself, and install it
# system-wide.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tool/libsodium-version.sh
source "$ROOT/tool/libsodium-version.sh"

WORK="$ROOT/.build/libsodium"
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

cd "libsodium-$VERSION"
./configure
make -j"$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2)"

SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"
$SUDO make install
command -v ldconfig >/dev/null 2>&1 && $SUDO ldconfig || true

echo "installed host libsodium $VERSION system-wide"
