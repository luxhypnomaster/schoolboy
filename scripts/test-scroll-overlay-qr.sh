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
# Keep a normal Activity behind the overlay instead of Launcher3's recents
# transition: the latter can intercept input even after overlay layout completes.
adb shell am start -W -a android.settings.SETTINGS
adb shell am start -W -n "$launcher"
wait_event OVERLAY_ACTIVATED 1
adb shell am start -W -n "$launcher"
# Do not guess the button center from a requested height. The window can still
# have its compact geometry while the Flutter layout already expanded.
wait_event CONNECTIONS_CONTROL_X_PX 1
wait_event CONNECTIONS_CONTROL_Y_PX 1
# Window geometry is not proof of input readiness. Wait until the background
# Activity owns focus again for consecutive samples.
adb shell am start -W -a android.settings.SETTINGS
stable=0
for _ in {1..20}; do
  if adb shell dumpsys window | awk '/mCurrentFocus=.*com.android.settings/ {found=1} END {exit !found}'; then
    stable=$((stable + 1))
    if [[ $stable -ge 2 ]]; then break; fi
  else
    stable=0
  fi
  sleep 1
done
if [[ $stable -lt 2 ]]; then
  printf '%s\n' 'Emulator background Activity did not settle before overlay tap' >&2
  adb shell dumpsys window | grep -E 'mCurrentFocus|mFocusedApp' >&2 || true
  exit 1
fi
read -r width height < <(adb shell wm size | tail -1 | awk -F ': ' '{print $NF}' | tr 'x\r' '  ')
connections_x=$(event_value CONNECTIONS_CONTROL_X_PX)
connections_y=$(event_value CONNECTIONS_CONTROL_Y_PX)
test "$connections_x" -ge 0
test "$connections_x" -lt "$width"
test "$connections_y" -ge 0
test "$connections_y" -lt "$height"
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
