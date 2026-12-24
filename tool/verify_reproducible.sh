#!/usr/bin/env bash
# Is a release build of Chaff reproducible on this machine?
set -euo pipefail

# Kept as text, not read from the comments above, so that editing them is safe.
usage() {
    cat <<'EOF'
Is a release build of Chaff reproducible on this machine?

  tool/verify_reproducible.sh build              two clean builds, compared
  tool/verify_reproducible.sh compare A.apk B.apk

`build` needs release signing material, as a real release does:
CHAFF_STORE_FILE, CHAFF_STORE_PASSWORD, CHAFF_KEY_ALIAS and
CHAFF_KEY_PASSWORD in the environment, or android/key.properties.
EOF
}

REPRO_WORK=""
trap '[ -n "$REPRO_WORK" ] && rm -rf "$REPRO_WORK"' EXIT

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APK_PATH="build/app/outputs/flutter-apk/app-release.apk"

sha() { shasum -a 256 "$1" | awk '{print $1}'; }

compare() {
    local A="$1" B="$2"
    [ -f "$A" ] || { echo "no such file: $A" >&2; exit 2; }
    [ -f "$B" ] || { echo "no such file: $B" >&2; exit 2; }

    local SA SB
    SA="$(sha "$A")"; SB="$(sha "$B")"
    echo "A  $SA  $A"
    echo "B  $SB  $B"
    echo

    if [ "$SA" = "$SB" ]; then
        echo "REPRODUCIBLE — the two builds are byte-identical."
        echo "Scope: same machine, same pinned toolchain. Not third-party"
        echo "verifiable, and the Flutter engine is a trusted prebuilt."
        return 0
    fi

    echo "NOT byte-identical. Attributing the difference rather than reporting"
    echo "a mismatch — which entries differ is the finding."
    echo

    local WORK; WORK="$(mktemp -d)"
    # Cleaned up on the way out of the script, not on return from this function:
    # a RETURN trap needs `functrace` to fire reliably, and a temp directory
    # surviving a crashed run is the lesser problem.
    REPRO_WORK="$WORK"

    # `unzip -v` carries the CRC-32 of each entry, which separates "the file
    # inside changed" from "only the container's bookkeeping changed". Columns
    # are: Length Method Size Cmpr Date Time CRC-32 Name.
    unzip -v "$A" | awk 'NF>7 && $7 ~ /^[0-9a-f]{8}$/ {print $7, $8}' | sort > "$WORK/a.crc"
    unzip -v "$B" | awk 'NF>7 && $7 ~ /^[0-9a-f]{8}$/ {print $7, $8}' | sort > "$WORK/b.crc"
    awk '{print $2}' "$WORK/a.crc" | sort > "$WORK/a.names"
    awk '{print $2}' "$WORK/b.crc" | sort > "$WORK/b.names"

    local ONLY_A ONLY_B
    ONLY_A="$(comm -23 "$WORK/a.names" "$WORK/b.names")"
    ONLY_B="$(comm -13 "$WORK/a.names" "$WORK/b.names")"
    if [ -n "$ONLY_A$ONLY_B" ]; then
        echo "== entries present in only one build =="
        [ -n "$ONLY_A" ] && echo "$ONLY_A" | sed 's/^/  only in A: /'
        [ -n "$ONLY_B" ] && echo "$ONLY_B" | sed 's/^/  only in B: /'
        echo
    fi

    echo "== entries whose CONTENT differs (CRC-32 mismatch) =="
    local CONTENT
    CONTENT="$(comm -3 "$WORK/a.crc" "$WORK/b.crc" | awk '{print $NF}' | sort -u)"
    if [ -n "$CONTENT" ]; then
        echo "$CONTENT" | sed 's/^/  /'
    else
        echo "  (none — every entry's content is identical)"
        echo
        echo "  So the difference is NOT in what the APK contains. It is in the"
        echo "  container: entry order, timestamps, compression, or the"
        echo "  signature block. That distinction matters — it means the build"
        echo "  is deterministic and the packaging is not."
    fi
    echo
    echo "== signature block =="
    echo "  APK signing writes a block outside the zip entries. If the content"
    echo "  above is identical, check whether signing alone is the difference"
    echo "  by comparing the unsigned intermediates:"
    echo "    build/app/intermediates/apk/release/"
    return 1
}

build_twice() {
    cd "$ROOT"

    echo "== toolchain pins =="
    tool/toolchain-versions.sh --check
    echo

    local OUT; OUT="${REPRO_OUT:-$(mktemp -d)}"
    mkdir -p "$OUT"
    echo "artifacts → $OUT"
    echo

    local i
    for i in 1 2; do
        echo "== build $i of 2 =="
        flutter clean >/dev/null
        # libsodium is NOT committed and is inside the reproducibility chain,
        # not beside it — `flutter clean` does not remove it, so the same .so is
        # used by both builds by construction.
        flutter build apk --release
        cp "$APK_PATH" "$OUT/build$i.apk"
        echo "  → $OUT/build$i.apk  $(sha "$OUT/build$i.apk")"
        echo
    done

    compare "$OUT/build1.apk" "$OUT/build2.apk"
}

case "${1:-}" in
    build)   build_twice ;;
    compare) compare "${2:?usage: verify_reproducible.sh compare A.apk B.apk}" \
                     "${3:?usage: verify_reproducible.sh compare A.apk B.apk}" ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
