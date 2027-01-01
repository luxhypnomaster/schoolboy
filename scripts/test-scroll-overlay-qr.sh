#!/usr/bin/env bash
set -euo pipefail

app=io.github.luxhypnomaster.scroll
launcher=$app/com.github.futpib.iroh_ssh_app.ScrollLauncherActivity

adb() {
  "${ANDROID_HOME:?}/platform-tools/adb" -s "${ANDROID_SERIAL:-emulator-5554}" "$@"
}

journal() {
  adb shell cat /sdcard/Download/SKL-DIAG.txt 2>/dev/null || true
}

wait_event() {
  local event=$1 count=$2
  for _ in {1..35}; do
    if [[ $(journal | awk -v event="$event" '$3 == event {count++} END {print count+0}') -ge $count ]]; then
      return
    fi
    sleep 1
  done
  printf 'Missing Android event %s (%s)\n' "$event" "$count" >&2
  journal | tail -100 >&2
  adb shell dumpsys window | grep -E 'mCurrentFocus|mFocusedApp' >&2 || true
  adb shell dumpsys input | grep -E 'recents_animation_input_consumer|Application Not Responding' >&2 || true
  adb shell dumpsys window windows | grep -A 30 -B 4 "$app" | tail -120 >&2 || true
  adb shell dumpsys input | grep -A 10 -B 4 "$app" | tail -100 >&2 || true
  return 1
}

event_value() {
  journal | awk -v event="$1" '$3 == event {split($4,a,"="); value=a[2]} END {print value}'
}

wait_camera() {
  local count=$1 events
  for _ in {1..20}; do
    events=$(adb shell dumpsys media.camera | awk -v app="$app" '
      /CONNECT/ && !/DISCONNECT/ && index($0, app) {count++}
      END {print count+0}
    ')
    if [[ $events -ge $count ]]; then
      return
    fi
    sleep 1
  done
  printf 'Camera service did not open a client for %s\n' "$app" >&2
  adb shell dumpsys media.camera | tail -100 >&2
  return 1
}

adb shell am force-stop "$app"
adb shell rm -f /sdcard/Download/SKL-DIAG.txt
adb shell pm grant "$app" android.permission.CAMERA
adb shell pm grant "$app" android.permission.POST_NOTIFICATIONS
adb shell wm dismiss-keyguard
# Settings explicitly hides non-system overlays. Use a normal emulator app.
background=
for pkg in com.android.calculator2 com.android.deskclock com.android.calendar; do
  component=$(adb shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p "$pkg" | tr -d '\r' | tail -1 || true)
  if [[ "$component" == "$pkg/"* ]]; then
    background=$component
    break
  fi
done
if [[ -z "$background" ]]; then
  printf '%s\n' 'No normal background Activity available for overlay test' >&2
  exit 1
fi
adb shell am start -W -n "$background"
adb shell am start -W -n "$launcher"
wait_event OVERLAY_ACTIVATED 1
wait_event OVERLAY_ACTIVITY_BACKGROUNDED 1
adb shell am start -W -n "$launcher"
# Do not guess the button center from a requested height. The window can still
# have its compact geometry while the Flutter layout already expanded.
wait_event CONNECTIONS_CONTROL_X_PX 1
wait_event CONNECTIONS_CONTROL_Y_PX 1
read -r width height < <(adb shell wm size | tail -1 | awk -F ': ' '{print $NF}' | tr 'x\r' '  ')
connections_x=$(event_value CONNECTIONS_CONTROL_X_PX)
connections_y=$(event_value CONNECTIONS_CONTROL_Y_PX)
test "$connections_x" -ge 0
test "$connections_x" -lt "$width"
test "$connections_y" -ge 0
test "$connections_y" -lt "$height"

# A laid-out overlay can still be hidden by WindowManager. Verify the input
# window is visible and the measured point falls inside its touchable region.
adb shell am start -W -n "$background"
stable=0
for _ in {1..20}; do
  if adb shell dumpsys window | awk -v pkg="${background%%/*}" '/mCurrentFocus=/ && index($0, pkg "/") {found=1} END {exit !found}' &&
     adb shell dumpsys input | awk -v app="$app" -v x="$connections_x" -v y="$connections_y" '
       /name=/ && index($0, " " app ",") && !/NOT_VISIBLE|NOT_TOUCHABLE/ {
         region=$0
         sub(/^.*touchableRegion=/, "", region)
         if (match(region, /^\[-?[0-9]+,-?[0-9]+\]\[-?[0-9]+,-?[0-9]+\]/)) {
           region=substr(region, RSTART, RLENGTH)
           gsub(/\]\[/, ",", region)
           gsub(/\[|\]/, "", region)
           split(region, b, ",")
           if (x >= b[1] && x < b[3] && y >= b[2] && y < b[4]) found=1
         }
       }
       END {exit !found}
     '; then
    stable=$((stable + 1))
    if [[ $stable -ge 2 ]]; then break; fi
  else
    stable=0
  fi
  sleep 1
done
if [[ $stable -lt 2 ]]; then
  printf '%s\n' 'Overlay did not become visible and touchable at the measured point' >&2
  adb shell dumpsys window | grep -E 'mCurrentFocus|mFocusedApp' >&2 || true
  adb shell dumpsys window windows | grep -A 30 -B 4 "$app" | tail -120 >&2 || true
  adb shell dumpsys input | grep -E "name=.*$app|recents_animation_input_consumer|Application Not Responding" >&2 || true
  exit 1
fi
adb shell dumpsys input | grep -E "name=.*$app|recents_animation_input_consumer|Application Not Responding" || true
printf 'Tap connections at measured screen coordinates (%s, %s)\n' "$connections_x" "$connections_y"
adb shell input tap "$connections_x" "$connections_y"
wait_event CONNECTIONS_OPEN_REQUEST 1
wait_event CONNECTIONS_ROUTE_PUSH 1
wait_event QR_CONTROL_X_PX 1
wait_event QR_CONTROL_Y_PX 1

for scan in 1 2; do
  qr_x=$(event_value QR_CONTROL_X_PX)
  qr_y=$(event_value QR_CONTROL_Y_PX)
  test "$qr_x" -ge 0
  test "$qr_x" -lt "$width"
  test "$qr_y" -ge 0
  test "$qr_y" -lt "$height"
  printf 'Tap QR (%s, %s), scan %s\n' "$qr_x" "$qr_y" "$scan"
  adb shell input tap "$qr_x" "$qr_y"
  wait_event QR_ROUTE_PUSH "$scan"
  wait_camera "$scan"
  adb shell input keyevent KEYCODE_BACK
  wait_event QR_ACTIVITY_FINISHED "$scan"
  wait_event WINDOW_SHOW "$scan"
done
printf '%s\n' 'Emulator: Scroll opened the camera twice, canceled both scans and restored the overlay.'

# Exit through the native notification; no Flutter channel or SSH reply is used.
exit_point=
for _ in {1..10}; do
  adb shell cmd statusbar expand-notifications
  adb shell rm -f /sdcard/scroll-exit.xml
  adb shell uiautomator dump /sdcard/scroll-exit.xml >/dev/null 2>&1 || true
  exit_point=$(adb shell cat /sdcard/scroll-exit.xml 2>/dev/null | python3 -c '
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.stdin)
    for node in root.iter("node"):
        if (node.get("text") == "Закрыть приложение и подключения"
                and node.get("package") == "com.android.systemui"):
            b = list(map(int, re.findall(r"\d+", node.get("bounds", ""))))
            if len(b) == 4:
                print((b[0]+b[2])//2, (b[1]+b[3])//2)
                break
except ET.ParseError:
    pass
' || true)
  [[ -n "$exit_point" ]] && break
  sleep 1
done
test -n "$exit_point"
read -r exit_x exit_y <<< "$exit_point"
adb shell dumpsys window | grep -E "mCurrentFocus|mFocusedApp" || true
printf "Tap native exit notification (%s, %s)\n" "$exit_x" "$exit_y"
adb shell input tap "$exit_x" "$exit_y"
wait_event WINDOW_NATIVE_EXIT 1
adb shell cmd statusbar collapse
# Verify launch after native exit, independently of any reachable peer.
trap 'adb shell svc wifi enable; adb shell svc data enable' EXIT
adb shell svc wifi disable
adb shell svc data disable
activations=$(journal | awk '$3 == "OVERLAY_ACTIVATED" {n++} END {print n+0}')
backgrounded=$(journal | awk '$3 == "OVERLAY_ACTIVITY_BACKGROUNDED" {n++} END {print n+0}')
adb shell am start -W -n "$background"
adb shell am start -W -n "$launcher"
wait_event OVERLAY_ACTIVATED "$((activations+1))"
wait_event OVERLAY_ACTIVITY_BACKGROUNDED "$((backgrounded+1))"
adb shell am start -W -n "$launcher"
wait_event OVERLAY_ACTIVATED "$((activations+2))"
wait_event OVERLAY_ACTIVITY_BACKGROUNDED "$((backgrounded+2))"
printf '%s\n' 'Emulator: native exit and two launches with networking disabled passed.'
