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
  journal | tail -60 >&2
  return 1
}

tap_scan() {
  local position x y
  for _ in {1..8}; do
    adb shell uiautomator dump /sdcard/scroll-ci.xml >/dev/null 2>&1 || continue
    if position=$(adb shell cat /sdcard/scroll-ci.xml | python3 -c '
import re, sys, xml.etree.ElementTree as ET
for node in ET.parse(sys.stdin).iter("node"):
    if any("Scan QR code" in node.get(field, "") for field in ("content-desc", "text")):
        if node.get("enabled") != "true":
            continue
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds", "")))
        print((x1 + x2) // 2, (y1 + y2) // 2)
        break
else:
    sys.exit(1)
'); then
      read -r x y <<< "$position"
      adb shell input tap "$x" "$y"
      return
    fi
    sleep 1
  done
  printf 'Scanner button not accessible in Scroll connections\n' >&2
  journal | tail -60 >&2
  return 1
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
adb shell am start -W -n "$launcher"
wait_event OVERLAY_ACTIVATED 1
adb shell am start -W -n "$launcher"
wait_event OVERLAY_HEIGHT_PX 1
read -r width height < <(adb shell wm size | tail -1 | awk -F ': ' '{print $NF}' | tr 'x\r' '  ')
overlay_y=$(journal | awk '$3 == "OVERLAY_SCREEN_Y_PX" {split($4,a,"="); y=a[2]} END {print y}')
overlay_height=$(journal | awk '$3 == "OVERLAY_HEIGHT_PX" {split($4,a,"="); h=a[2]} END {print h}')
test "$overlay_height" -gt 0
test "$((overlay_y + overlay_height / 2))" -lt "$height"
adb shell input tap "$((width / 2))" "$((overlay_y + overlay_height / 2))"

for scan in 1 2; do
  tap_scan
  wait_event QR_ROUTE_PUSH "$scan"
  wait_camera "$scan"
  adb shell input keyevent KEYCODE_BACK
  wait_event QR_ACTIVITY_FINISHED "$scan"
  wait_event WINDOW_SHOW "$scan"
done
printf '%s\n' 'Emulator: Scroll opened the camera twice, canceled both scans and restored the overlay.'
