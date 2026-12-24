#!/usr/bin/env bash
# Single source of truth for the build toolchain.

FLUTTER_VERSION="3.44.0"

# Gradle 9.1.0.
GRADLE_VERSION="9.1.0"
GRADLE_SHA256="b84e04fa845fecba48551f425957641074fcc00a88a84d2aae5808743b35fc85"

# Enforced in android/settings.gradle.kts; mirrored here only so `--check` can
# notice a bump that nobody wrote down.
AGP_VERSION="9.0.1"
KOTLIN_VERSION="2.3.20"

# `--check` — verify every mirrored pin against the file that enforces it.
# Sourcing this script must stay side-effect free, so this only runs when the
# script is executed directly with that flag.
if [ "${BASH_SOURCE[0]}" = "${0}" ] && [ "${1:-}" = "--check" ]; then
    set -euo pipefail
    ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    FAILED=0

    fail() { echo "  DRIFT: $1" >&2; FAILED=1; }

    WRAPPER="$ROOT/android/gradle/wrapper/gradle-wrapper.properties"
    grep -q "gradle-${GRADLE_VERSION}-all.zip" "$WRAPPER" \
        || fail "gradle-wrapper.properties does not name $GRADLE_VERSION"
    grep -q "distributionSha256Sum=${GRADLE_SHA256}" "$WRAPPER" \
        || fail "gradle-wrapper.properties checksum is not $GRADLE_SHA256"

    SETTINGS="$ROOT/android/settings.gradle.kts"
    grep -q "com.android.application\") version \"${AGP_VERSION}\"" "$SETTINGS" \
        || fail "settings.gradle.kts AGP is not $AGP_VERSION"
    grep -q "kotlin.android\") version \"${KOTLIN_VERSION}\"" "$SETTINGS" \
        || fail "settings.gradle.kts Kotlin is not $KOTLIN_VERSION"

    # CI is checked the other way round. It must NOT carry a version literal: it
    # sources this file, so a literal there would be a second source of truth
    # silently outranking the first.
    CI="$ROOT/.github/workflows/ci.yml"
    if grep -qE 'flutter-version: *[0-9]' "$CI"; then
        fail "ci.yml hardcodes a Flutter version; it must read this file"
    fi
    grep -q 'tool/toolchain-versions.sh' "$CI" \
        || fail "ci.yml does not source tool/toolchain-versions.sh"

    # The local toolchain is reported, not enforced: a developer on another
    # Flutter build is a fact worth printing, but only the release measurement
    # requires the pinned one — and it says so itself when they differ.
    if command -v flutter >/dev/null 2>&1; then
        LOCAL="$(flutter --version 2>/dev/null | awk '/^Flutter /{print $2; exit}')"
        if [ "$LOCAL" != "$FLUTTER_VERSION" ]; then
            echo "  NOTE: local Flutter is $LOCAL, pinned is $FLUTTER_VERSION" >&2
            echo "        a reproducibility measurement taken here is not" >&2
            echo "        comparable with one taken on the pinned version." >&2
        fi
    fi

    [ "$FAILED" -eq 0 ] && echo "toolchain pins agree"
    exit "$FAILED"
fi
