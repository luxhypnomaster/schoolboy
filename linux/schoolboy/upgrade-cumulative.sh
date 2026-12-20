#!/usr/bin/env bash
set -euo pipefail
[[ $EUID == 0 ]] || { echo 'Run with sudo'; exit 1; }
cd "$(dirname "$0")"
sha256sum --strict -c SHA256SUMS
bash -n schoolboy upgrade-iroh.sh
getent passwd schoolboy >/dev/null
runuser -u schoolboy -- test -x /home/schoolboy/.pi/agent/bin/pi
help=$(runuser -u schoolboy -- timeout 15s /home/schoolboy/.pi/agent/bin/pi --help)
[[ $help == *--session-dir* ]] || { echo 'Pi lacks --session-dir; no changes made'; exit 1; }
target=/usr/local/bin/schoolboy
test -f "$target"
backup="$target.backup-$(date +%Y%m%d-%H%M%S)"
cp -a "$target" "$backup"
stage=$(mktemp /usr/local/bin/.schoolboy.XXXXXX)
trap 'rm -f "$stage"' EXIT
install -m 755 schoolboy "$stage"
bash upgrade-iroh.sh "$PWD"
mv -f "$stage" "$target"
echo "Launcher updated; backup: $backup"
echo 'Open Schoolboy menu. Existing Pi session was not stopped.'
