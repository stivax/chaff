#!/usr/bin/env bash
# Driven from the host through adb, outside the Chaff process, because the
# failure being tested is the system destroying that process's activity: an
# in-process test dies with the thing it is checking.
set -u

DEVICE="${1:?device serial required (adb devices)}"
APK="${2:-}"
ROUNDS="${3:-3}"
PKG="ua.chaff.notebook"
ACT="$PKG/.MainActivity"
ADB="${ADB:-adb}"
a() { "$ADB" -s "$DEVICE" "$@"; }

command -v "$ADB" >/dev/null 2>&1 ||
  { echo "adb not found: put it in PATH or set ADB=/path/to/adb"; exit 1; }
a get-state >/dev/null 2>&1 || { echo "device $DEVICE not reachable"; exit 1; }

# The device clock as seconds.milliseconds, for `logcat -T`. Empty if the
# device's date has no %N; the caller then waits past the next whole second.
device_now_ms() {
  local t
  t="$(a shell date +%s.%N | tr -d '\r')"
  if printf '%s' "$t" | grep -Eq '^[0-9]+\.[0-9]{9}$'; then
    printf '%s\n' "${t%??????}"
  fi
}

# Non-finishing history records of $ACT, and their states, e.g. "1 STOPPED".
live_records() {
  a shell dumpsys activity activities | tr -d '\r' | awk -v act="$ACT" '
    /\* Hist +#[0-9]+: ActivityRecord\{/ {
      inrec = index($0, act " ") > 0 || index($0, act "}") > 0
      next
    }
    inrec && /finishing=/ {
      if ($0 ~ /finishing=false/) {
        n++
        if (match($0, /state=[A-Z_]+/)) st = st " " substr($0, RSTART + 6, RLENGTH - 6)
      }
      inrec = 0
    }
    END { print n + 0 st }'
}

if [ -n "$APK" ]; then
  echo "install -r $APK"
  a install -r "$APK" >/dev/null || { echo "install failed"; exit 1; }
  echo "apk sha256 $(shasum -a 256 "$APK" | cut -d' ' -f1)"
fi
a shell pm list packages | grep -qx "package:$PKG" || { echo "$PKG not installed"; exit 1; }

echo "device: $(a shell getprop ro.product.model | tr -d '\r'), Android $(a shell getprop ro.build.version.release | tr -d '\r') API $(a shell getprop ro.build.version.sdk | tr -d '\r')"
echo "navigation mode: $(a shell settings get secure navigation_mode | tr -d '\r')"

wait_for_ui() {
  for _ in $(seq 1 60); do
    if a shell uiautomator dump /sdcard/chaff_back_check.xml >/dev/null 2>&1 &&
       a shell cat /sdcard/chaff_back_check.xml 2>/dev/null |
         grep -o "package=\"$PKG\"[^>]*\(text\|content-desc\)=\"[^\"]\+\"" | grep -q .; then
      a shell rm -f /sdcard/chaff_back_check.xml
      return 0
    fi
    sleep 1
  done
  return 1
}

logcat_err="$(mktemp)"
trap 'rm -f "$logcat_err"' EXIT

failed=0
for round in $(seq 1 "$ROUNDS"); do
  echo "── round $round/$ROUNDS"
  a shell am force-stop "$PKG"
  a shell input keyevent 3 # start from Home so the task is fresh
  sleep 1
  a shell am start -W -a android.intent.action.MAIN \
    -c android.intent.category.LAUNCHER -n "$ACT" >/dev/null
  if ! wait_for_ui; then
    echo "  FAIL: no Flutter UI within 60 s"; failed=1; continue
  fi
  sleep 1

  focus="$(a shell dumpsys window | grep -m1 'mCurrentFocus=' | tr -d '\r')"
  case "$focus" in
    *"$PKG/"*) ;;
    *) echo "  FAIL (inconclusive): focus is not on Chaff before Back:$focus"
       failed=1; continue ;;
  esac

  since="$(device_now_ms)"
  if [ -z "$since" ]; then
    # No %N: start from the next whole second and press Back after it.
    since="$(( $(a shell date +%s | tr -d '\r') + 1 )).000"
    sleep 1.2
  fi
  a shell input keyevent 4
  sleep 4

  if ! all_events="$(a logcat -b events -d -T "$since" 2>"$logcat_err")"; then
    echo "  FAIL (inconclusive): events buffer unreadable: $(cat "$logcat_err")"
    failed=1; continue
  fi
  [ -s "$logcat_err" ] && echo "  logcat stderr: $(cat "$logcat_err")"
  events="$(printf '%s\n' "$all_events" | grep "$PKG")"
  finished="$(printf '%s\n' "$events" | grep -E '(am|wm)_finish_activity')"
  stopped="$(printf '%s\n' "$events" | grep -E '(am|wm)_on_stop_called')"
  records="$(live_records)"
  present="${records%% *}"

  verdict=PASS
  [ -n "$finished" ] && verdict=FAIL
  [ -z "$stopped" ] && verdict=FAIL
  [ "$present" -eq 0 ] && verdict=FAIL
  echo "  events since:  $since (device clock)"
  echo "  finish events: ${finished:-none}"
  echo "  stop events:   ${stopped:-none}"
  echo "  non-finishing activity records (states): $records"
  echo "  $verdict"
  [ "$verdict" = PASS ] || failed=1
done

[ "$failed" -eq 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit "$failed"
