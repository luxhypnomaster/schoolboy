#!/usr/bin/env bash
set -euo pipefail

app=io.github.luxhypnomaster.scroll
app_data=/data/user/0/$app
a=$1
b=$2

adb() {
  "${ANDROID_HOME:?}/platform-tools/adb" -s "${ANDROID_SERIAL:-emulator-5554}" "$@"
}

for attempt in {1..12}; do
  if [[ "$(adb shell id -u 2>/dev/null | tr -d '\r')" == 0 ]]; then
    break
  fi
  adb root || true
  sleep 4
done
test "$(adb shell id -u | tr -d '\r')" = 0

adb install "$a"
adb shell am start -n "$app/com.github.futpib.iroh_ssh_app.MainActivity"
adb shell am force-stop "$app"

# Install syntactically valid sample data through the test emulator's root shell.
# No private keys, host addresses or signatures are written to the evidence.
uid=$(adb shell stat -c %u "$app_data" | tr -d '\r')
adb shell mkdir -p "$app_data/files" "$app_data/app_flutter/ssh_keys"
adb shell chown "$uid:$uid" "$app_data/files" "$app_data/app_flutter" "$app_data/app_flutter/ssh_keys"
adb shell "printf '%s' '{\"height\":0.63,\"pink\":true,\"disconnected\":true}' > '$app_data/files/scroll.json'"
adb shell "printf '%s' '[{\"target\":\"fixture@example.invalid\",\"connectionType\":\"ssh\"}]' > '$app_data/app_flutter/connections.json'"
adb shell "printf '%s' '{}' > '$app_data/app_flutter/known_hosts.json'"
fixture_dir=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/scroll-update-key.XXXXXXXX")
fixture_key="$fixture_dir/key"
trap 'rm -f "$fixture_key" "$fixture_key.pub"; rmdir "$fixture_dir"' EXIT
ssh-keygen -q -t ed25519 -N '' -f "$fixture_key"
adb push "$fixture_key" "$app_data/app_flutter/ssh_keys/update-fixture" >/dev/null
adb shell "chown '$uid:$uid' '$app_data/files/scroll.json' '$app_data/app_flutter/connections.json' '$app_data/app_flutter/known_hosts.json' '$app_data/app_flutter/ssh_keys/update-fixture'"
adb shell "restorecon -RF '$app_data/files' '$app_data/app_flutter'"
read_checksums() {
  adb shell sha256sum "$app_data/files/scroll.json" \
    "$app_data/app_flutter/connections.json" "$app_data/app_flutter/known_hosts.json" \
    "$app_data/app_flutter/ssh_keys/update-fixture"
}

before=$(read_checksums)
adb shell cmd appops set "$app" SYSTEM_ALERT_WINDOW allow
adb install -r "$b"
after=$(read_checksums)
test "$before" = "$after"
test "$(adb shell stat -c %u "$app_data" | tr -d '\r')" = "$uid"
adb shell cmd appops get "$app" SYSTEM_ALERT_WINDOW | grep -q 'SYSTEM_ALERT_WINDOW: allow'
adb shell dumpsys package "$app" | grep -E 'versionCode=|versionName='
adb shell am start -W -n "$app/com.github.futpib.iroh_ssh_app.MainActivity"
sleep 2
adb shell pidof "$app"
printf '%s\n' 'Emulator: two release-signed APKs updated in place; app UID, overlay permission and data checksums match.'
