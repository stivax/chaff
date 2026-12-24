#!/usr/bin/env bash
# The signing certificate's SHA-256 fingerprint, read from a keystore and from a
# built APK — and compared.
set -euo pipefail

# Kept as text, not read from the comments above, so that editing them is safe.
usage() {
    cat <<'EOF'
The signing certificate's SHA-256 fingerprint, from a keystore and from an APK.

  tool/signing_fingerprint.sh --keystore <file> [--alias A] [--storepass P]
  tool/signing_fingerprint.sh --apk <file>
  tool/signing_fingerprint.sh --keystore <file> --apk <file>   compare the two

Without --storepass it prompts. A password on a command line stays in the
shell history.
EOF
}

KEYSTORE="" APK="" ALIAS="" STOREPASS=""

while [ $# -gt 0 ]; do
    case "$1" in
        --keystore) KEYSTORE="$2"; shift 2 ;;
        --apk)      APK="$2";      shift 2 ;;
        --alias)    ALIAS="$2";    shift 2 ;;
        --storepass) STOREPASS="$2"; shift 2 ;;
        -h|--help)  usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

[ -n "$KEYSTORE" ] || [ -n "$APK" ] || {
    echo "usage: signing_fingerprint.sh [--keystore F] [--apk F]" >&2; exit 2; }

# Normalise to bare uppercase hex with no colons, so the two sources are
# compared as values rather than as whatever formatting each tool prints.
normalise() { tr -d ': \t' | tr '[:lower:]' '[:upper:]'; }

FROM_KEYSTORE="" FROM_APK=""

if [ -n "$KEYSTORE" ]; then
    [ -f "$KEYSTORE" ] || { echo "no such keystore: $KEYSTORE" >&2; exit 2; }
    ARGS=(-list -v -keystore "$KEYSTORE")
    [ -n "$ALIAS" ] && ARGS+=(-alias "$ALIAS")
    [ -n "$STOREPASS" ] && ARGS+=(-storepass "$STOREPASS")
    FROM_KEYSTORE="$(keytool "${ARGS[@]}" 2>/dev/null \
        | awk '/SHA256:/{print $2; exit}' | normalise)"
    [ -n "$FROM_KEYSTORE" ] || {
        echo "could not read a SHA-256 fingerprint from $KEYSTORE" >&2
        echo "(wrong password, or the alias does not exist)" >&2; exit 1; }
    echo "keystore  $FROM_KEYSTORE"
fi

if [ -n "$APK" ]; then
    [ -f "$APK" ] || { echo "no such apk: $APK" >&2; exit 2; }
    APKSIGNER="$(ls "$HOME"/Library/Android/sdk/build-tools/*/apksigner 2>/dev/null | tail -1)"
    [ -n "$APKSIGNER" ] || { echo "apksigner not found in the SDK" >&2; exit 2; }
    # `--print-certs` reports one line per signature scheme; they carry the same
    # certificate, so the first SHA-256 is taken and the rest ignored.
    FROM_APK="$("$APKSIGNER" verify --print-certs "$APK" 2>/dev/null \
        | awk '/SHA-256 digest:/{print $NF; exit}' | normalise)"
    [ -n "$FROM_APK" ] || {
        echo "could not read a certificate from $APK — is it signed?" >&2; exit 1; }
    echo "apk       $FROM_APK"
fi

if [ -n "$FROM_KEYSTORE" ] && [ -n "$FROM_APK" ]; then
    if [ "$FROM_KEYSTORE" = "$FROM_APK" ]; then
        echo "MATCH — the apk was signed by this keystore"
    else
        echo "MISMATCH — the apk was NOT signed by this keystore" >&2
        exit 1
    fi
fi
