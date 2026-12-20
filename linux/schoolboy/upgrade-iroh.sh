#!/usr/bin/env bash
set -euo pipefail
[[ $EUID == 0 && $# -ge 1 && $# -le 2 ]] || { echo "Usage: sudo bash $0 ARTIFACT_DIR SYSTEMD_UNIT"; exit 1; }
dir=$(realpath "$1")
unit=${2:-}
ctl=(systemctl)
account=schoolboy
uid=$(id -u "$account")
userctl=(runuser -u "$account" -- env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user)
if [[ -z $unit ]]; then
  units=()
  while read -r name _; do
    p=$(systemctl show -p MainPID --value "$name")
    [[ $p =~ ^[1-9][0-9]*$ ]] || continue
    exe=$(readlink -e "/proc/$p/exe" || true)
    case "${exe##*/}" in iroh-ssh|iroh-ssh.linux) units+=("$name");; esac
  done < <(systemctl list-units --type=service --state=running --no-legend --plain)
  if [[ ${#units[@]} == 0 && -S /run/user/$uid/bus ]]; then
    ctl=("${userctl[@]}")
    while read -r name _; do
      p=$("${ctl[@]}" show -p MainPID --value "$name")
      [[ $p =~ ^[1-9][0-9]*$ ]] || continue
      exe=$(readlink -e "/proc/$p/exe" || true)
      case "${exe##*/}" in iroh-ssh|iroh-ssh.linux) units+=("$name");; esac
    done < <("${ctl[@]}" list-units --type=service --state=running --no-legend --plain)
  fi
  [[ ${#units[@]} == 1 ]] || { echo "Cannot uniquely identify Iroh service"; exit 1; }
  unit=${units[0]}
fi
[[ $unit =~ ^[a-zA-Z0-9_.@-]+\.service$ ]]
cd "$dir"
sha256sum --strict -c SHA256SUMS
grep -Fx d908e64d5b4c5a8ca79ab6b87fe561895f229b4b upstream-commit.txt
candidate="$dir/iroh-ssh"
chmod +x "$candidate"
[[ $("$candidate" version) == "iroh-ssh version 0.2.12" ]]
pid=$("${ctl[@]}" show -p MainPID --value "$unit")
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
if [[ -z $keydir ]]; then
  home=$(getent passwd "$owner" | cut -d: -f6)
  [[ $home == /* ]]
  keydir="$home/.ssh"
fi
# Require existing key pair and verify identity before replacement.
[[ $keydir == /* && -f $keydir/irohssh_ed25519 && -f $keydir/irohssh_ed25519.pub ]] || { echo "Existing absolute key directory required; no changes made"; exit 1; }
identity() {
  runuser -u "$owner" -- "$1" info --key-dir "$keydir" | grep -oE '@[a-f0-9]{64}' | sort -u
}
# Stage in the same directory, accessible to the service account.
stage=$(mktemp "$(dirname "$old")/.iroh-upgrade.XXXXXX")
trap 'rm -f "$stage"' EXIT
install -m 755 "$candidate" "$stage"
home=$(getent passwd "$owner" | cut -d: -f6)
key_snapshot() {
  for d in "$keydir" "$home/.ssh" /etc/ssh; do
    [[ -d $d ]] || continue
    find "$d" -maxdepth 1 -type f -print0 | sort -z | xargs -0 -r sha256sum
  done
}
umask 077
install -d -m 700 /var/lib/schoolboy/upgrade-backups
vault=$(mktemp -d /var/lib/schoolboy/upgrade-backups/keys.XXXXXXXX)
roots=("$keydir" /etc/ssh)
[[ ! -d "$home/.ssh" || "$keydir" == "$home/.ssh" ]] || roots+=("$home/.ssh")
tar --acls --xattrs --numeric-owner -cpf "$vault/keys.tar" -- "${roots[@]}"
keys_before=$(key_snapshot)
echo "Protected local backup: $vault"
before=$(identity "$old")
[[ -n $before && $before == "$(identity "$stage")" ]]
backup="$old.backup-$(date +%Y%m%d-%H%M%S)"
cp -a -- "$old" "$backup"
rollback() {
  "${ctl[@]}" stop "$unit" || true
  cp -a -- "$backup" "$old" || return 1
  tar --acls --xattrs --numeric-owner -xpf "$vault/keys.tar" -C / || return 1
  [[ "$(key_snapshot)" == "$keys_before" ]] || { echo "Rollback key verification failed"; return 1; }
  "${ctl[@]}" start "$unit" || return 1
  [[ "$(identity "$old")" == "$before" ]] || return 1
  echo "Rollback verified"
}
"${ctl[@]}" stop "$unit"
if ! mv -f -- "$stage" "$old" || ! "${ctl[@]}" start "$unit"; then rollback; exit 1; fi
sleep 3
if ! "${ctl[@]}" is-active --quiet "$unit" || [[ "$(identity "$old")" != "$before" || "$(key_snapshot)" != "$keys_before" ]]; then rollback; exit 1; fi
printf 'PASS: key file hashes unchanged\n'
printf 'PASS: endpoint unchanged: %s\nBackup: %s\n' "$before" "$backup"
