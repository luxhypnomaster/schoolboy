#!/usr/bin/env bash
set -euo pipefail
[[ $EUID == 0 && $# == 2 ]] || { echo "Usage: sudo bash $0 ARTIFACT_DIR SYSTEMD_UNIT"; exit 1; }
dir=$(realpath "$1")
unit=$2
[[ $unit =~ ^[a-zA-Z0-9_.@-]+\.service$ ]]
cd "$dir"
sha256sum --strict -c SHA256SUMS
grep -Fx d908e64d5b4c5a8ca79ab6b87fe561895f229b4b upstream-commit.txt
candidate="$dir/iroh-ssh"
chmod +x "$candidate"
[[ $("$candidate" version) == "iroh-ssh version 0.2.12" ]]
pid=$(systemctl show -p MainPID --value "$unit")
[[ $pid =~ ^[1-9][0-9]*$ ]]
old=$(readlink -e "/proc/$pid/exe")
[[ $(basename "$old") == iroh-ssh || $(basename "$old") == iroh-ssh.linux ]]
[[ -f $old && ! -L $old ]]
owner=$(ps -o user:32= -p "$pid" | xargs)
mapfile -d '' -t args < "/proc/$pid/cmdline"
keydir=
for ((i=1;i<${#args[@]};i++)); do
  case "${args[i]}" in
    --key-dir) keydir=${args[i+1]};;
    --key-dir=*) keydir=${args[i]#*=};;
  esac
done
# Refuse ambiguous implicit paths; operator must verify the live configuration.
[[ $keydir == /* && -f $keydir/irohssh_ed25519 && -f $keydir/irohssh_ed25519.pub ]] || { echo "Explicit existing absolute --key-dir required; no changes made"; exit 1; }
identity() {
  runuser -u "$owner" -- "$1" info --key-dir "$keydir" | grep -oE '@[a-f0-9]{64}' | sort -u
}
# Stage in the same directory, accessible to the service account.
stage=$(mktemp "$(dirname "$old")/.iroh-upgrade.XXXXXX")
trap 'rm -f "$stage"' EXIT
install -m 755 "$candidate" "$stage"
before=$(identity "$old")
[[ -n $before && $before == "$(identity "$stage")" ]]
backup="$old.backup-$(date +%Y%m%d-%H%M%S)"
cp -a -- "$old" "$backup"
rollback() {
  systemctl stop "$unit" || true
  cp -a -- "$backup" "$old"
  systemctl start "$unit"
}
systemctl stop "$unit"
if ! mv -f -- "$stage" "$old" || ! systemctl start "$unit"; then rollback; exit 1; fi
sleep 3
if ! systemctl is-active --quiet "$unit" || [[ "$(identity "$old")" != "$before" ]]; then rollback; exit 1; fi
printf 'PASS: endpoint unchanged: %s\nBackup: %s\n' "$before" "$backup"
