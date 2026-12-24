#!/usr/bin/env bash
# Every native library in an APK must have a LOAD alignment of at least 16 KB.
set -euo pipefail

APK="${1:?usage: check_alignment.sh <apk>}"
READELF="$(ls "$HOME"/Library/Android/sdk/ndk/*/toolchains/llvm/prebuilt/*/bin/llvm-readelf 2>/dev/null | tail -1)"
[ -n "$READELF" ] || { echo "llvm-readelf not found in the NDK" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
unzip -q "$APK" 'lib/*' -d "$WORK"

FAILED=0
while IFS= read -r SO; do
    ALIGN="$("$READELF" -l "$SO" | awk '/LOAD/{print $NF; exit}')"
    BYTES=$((ALIGN))
    printf '%-44s %s\n' "${SO#"$WORK"/lib/}" "$ALIGN"
    if [ "$BYTES" -lt 16384 ]; then
        echo "  NOT 16 KB ALIGNED — this blocks Play for targetSdk 35+" >&2
        FAILED=1
    fi
done < <(find "$WORK/lib" -name '*.so' | sort)

exit "$FAILED"
