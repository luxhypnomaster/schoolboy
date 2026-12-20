#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID == 0 ]] || { echo 'Run with sudo'; exit 1; }
install -d -m 755 /var/log/schoolboy
log=$(mktemp /var/log/schoolboy/upgrade.XXXXXXXX.log)
exec > >(tee -a "$log") 2>&1
trap 'rc=$?; echo "ERROR line $LINENO, code $rc; log: $log"; exit "$rc"' ERR
echo "Log: $log"
cd "$(dirname "$0")"
[[ $(uname -m) == x86_64 ]]
sha256sum --strict -c SHA256SUMS
for cmd in tmux curl flock timeout runuser systemctl; do command -v "$cmd" >/dev/null; done
for script in schoolboy upgrade-iroh.sh; do bash -n "$script"; done
home=$(getent passwd schoolboy | cut -d: -f6)
[[ $home == /* ]]
target=/usr/local/bin/schoolboy
test -f "$target"
backup="$target.backup-$(date +%Y%m%d-%H%M%S)"
cp -a "$target" "$backup"
stage=$(mktemp /usr/local/bin/.schoolboy.XXXXXX)
trap 'rm -f "$stage"' EXIT
install -m 755 schoolboy "$stage"
mv -f "$stage" "$target"
install -D -m 644 schoolboy.desktop /usr/local/share/applications/schoolboy.desktop
install -D -m 644 schoolboy.png /usr/local/share/icons/hicolor/512x512/apps/schoolboy.png
legacy=/home/sulfi/Desktop/Schoolboy.desktop
if [[ -f $legacy && ! -L $legacy ]] && id sulfi >/dev/null 2>&1; then
  install -o sulfi -g "$(id -gn sulfi)" -m 755 schoolboy.desktop "$legacy"
fi
echo "Launcher updated; backup: $backup"
helpfile=$(mktemp)
if ! runuser -u schoolboy -- timeout 15s "$home/.pi/agent/bin/pi" --help > "$helpfile" 2>&1; then
  echo 'WARNING: Pi help failed; restart may be unavailable'
elif ! grep -q -- --session-dir "$helpfile"; then
  echo 'WARNING: Pi lacks --session-dir; reset will refuse to stop existing session'
fi
rm -f "$helpfile"
if ! bash upgrade-iroh.sh "$PWD"; then
  echo "PARTIAL: menu updated; Iroh upgrade failed. See $log"
  exit 1
fi
echo "PASS: cumulative update; log: $log"
