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
adb shell am start -W -n "$launcher"
wait_event OVERLAY_ACTIVATED 1
adb shell am start -W -n "$launcher"
wait_event OVERLAY_HEIGHT_PX 1
read -r width height < <(adb shell wm size | tail -1 | awk -F ': ' '{print $NF}' | tr 'x\r' '  ')
overlay_y=$(event_value OVERLAY_SCREEN_Y_PX)
overlay_height=$(event_value OVERLAY_HEIGHT_PX)
test "$overlay_height" -gt 0
test "$((overlay_y + overlay_height / 2))" -lt "$height"
adb shell input tap "$((width / 2))" "$((overlay_y + overlay_height / 2))"
wait_event QR_CONTROL_X_PX 1
wait_event QR_CONTROL_Y_PX 1

for scan in 1 2; do
  adb shell input tap "$(event_value QR_CONTROL_X_PX)" "$(event_value QR_CONTROL_Y_PX)"
  wait_event QR_ROUTE_PUSH "$scan"
  wait_camera "$scan"
  adb shell input keyevent KEYCODE_BACK
  wait_event QR_ACTIVITY_FINISHED "$scan"
  wait_event WINDOW_SHOW "$scan"
done
printf '%s\n' 'Emulator: Scroll opened the camera twice, canceled both scans and restored the overlay.'
