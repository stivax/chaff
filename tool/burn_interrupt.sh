#!/usr/bin/env bash
# The criterion is "the alias set is identical before a burn, after a burn, and
# after a burn KILLED INSIDE the window between deletion and regeneration". The
# kill has to come from outside the process, so this drives it with adb.
set -u

DEVICE="${1:-}"
ROUNDS="${2:-4}"
PKG="ua.chaff.notebook"
DEV_ARG=""; [ -n "$DEVICE" ] && DEV_ARG="-d $DEVICE"
ADB_ARG=""; [ -n "$DEVICE" ] && ADB_ARG="-s $DEVICE"

interrupted=0

for round in $(seq 1 "$ROUNDS"); do
  echo "── round $round/$ROUNDS ─────────────────────────────────────────"

  # shellcheck disable=SC2086
  flutter test integration_test/burn_loop_device_test.dart $DEV_ARG >/dev/null 2>&1 &
  loop_pid=$!

  # WAIT FOR STATE, NEVER FOR A TIMER.
  installed=0
  for _ in $(seq 1 120); do
    # shellcheck disable=SC2086
    if adb $ADB_ARG shell pm list packages 2>/dev/null | grep -q "$PKG"; then
      installed=1
      break
    fi
    sleep 2
  done
  if [ "$installed" -eq 0 ]; then
    echo "  the app never installed — the build is probably still running"
    kill -9 $loop_pid 2>/dev/null
    continue
  fi
  # Let the burn loop actually get going before interrupting it. Too short and
  # the kill lands before ensureKeys() has finished, which reads as zero aliases
  # and looks like a much more alarming result than it is.
  sleep 12

  # Kill the flutter host FIRST, with SIGKILL so it has no chance to run its
  # teardown — that teardown is the `adb uninstall` which destroys the very
  # evidence this is trying to collect.
  pkill -9 -f "burn_loop_device_test" 2>/dev/null
  kill -9 $loop_pid 2>/dev/null
  wait $loop_pid 2>/dev/null
  sleep 1
  # shellcheck disable=SC2086
  adb $ADB_ARG shell am force-stop "$PKG"
  sleep 2

  # shellcheck disable=SC2086
  if ! adb $ADB_ARG shell pm list packages | grep -q "$PKG"; then
    echo "  the app was uninstalled anyway — this round proves nothing"
    continue
  fi

  # shellcheck disable=SC2086
  out=$(flutter test integration_test/burn_repair_device_test.dart $DEV_ARG 2>&1)
  echo "$out" | grep -E "^\[device\]|All tests passed|Some tests failed"

  # A round that never produced a reading did not fail the criterion — it failed
  # to run.
  if ! echo "$out" | grep -q "aliases found at startup:"; then
    echo "  the round never produced a reading — install or launch failed."
    echo "  Inconclusive, not a failure."
    continue
  fi
  if ! echo "$out" | grep -q "All tests passed"; then
    echo "FAIL: the alias set was NOT whole after an ordinary start. A burn"
    echo "      interrupted by a crash therefore leaves a permanently missing"
    echo "      Keystore entry, which announces that a burn happened."
    exit 1
  fi
  # ONLY exactly two aliases, with chaff.burn the missing one, is the state this
  # experiment is after.
  if echo "$out" | grep -q "aliases found at startup: 2 "; then
    if echo "$out" | grep -q "chaff.burn"; then
      echo "  ! two aliases, but chaff.burn is present — something OTHER than"
      echo "    the burn window removed a key. That is a finding, not a pass."
      exit 1
    fi
    interrupted=$((interrupted + 1))
    echo "  ^ the kill landed INSIDE the window: chaff.burn was missing at"
    echo "    startup, and the repair restored it"
  elif ! echo "$out" | grep -q "aliases found at startup: 3 "; then
    echo "  (neither 2 nor 3 aliases — the kill landed before setup finished;"
    echo "   this round proves nothing either way)"
  fi
done

echo
echo "════════════════════════════════════════════════════════════════"
echo "rounds: $ROUNDS   kills that landed inside the window: $interrupted"
if [ "$interrupted" -eq 0 ]; then
  echo
  echo "INCONCLUSIVE, and it must not be read as a pass. Every kill landed"
  echo "outside the delete/regenerate window, so the repair path was never"
  echo "exercised. Raise the round count and run it again."
  exit 2
fi
echo "PASS: the alias set was whole after every round, including the"
echo "interrupted ones."
