#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID == 0 && $# -ge 1 && $# -le 2 ]]
mode=${2:-live}
umask 077
install -d -m 700 /var/log/schoolboy /var/lib/schoolboy/upgrade-backups
exec > >(tee -a "$(mktemp /var/log/schoolboy/iroh.XXXXXXXX.log)") 2>&1
exec 9>/run/lock/schoolboy-iroh.lock
flock -n 9
cd "$1"
sha256sum --strict -c SHA256SUMS
home=$(getent passwd schoolboy | cut -d: -f6)
[[ $home == /* ]]
old="$home/.local/bin/iroh-ssh"
keys="$home/.config/iroh-ssh"
[[ -f $old && ! -L $old && -d $keys ]]
mapfile -t pids < <(pgrep -u schoolboy -x iroh-ssh || true)
if [[ $mode == recover ]]; then
  [[ ${#pids[@]} == 0 ]]
  # Require evidence of the prior standalone installation and unchanged binary/keys.
  found=0
  for b in /var/lib/schoolboy/upgrade-backups/standalone.*; do
    [[ -f $b/iroh-ssh && -f $b/keys.tar && $(stat -c %u "$b") == 0 ]] || continue
    cmp -s "$old" "$b/iroh-ssh" || continue
    tar -df "$b/keys.tar" -C "$home/.config" >/dev/null 2>&1 || continue
    found=1; break
  done
  [[ $found == 1 ]] || { echo "No matching standalone recovery backup"; exit 1; }
  args=("$old" server --persist --key-dir "$keys" --ssh-port 22)
else
[[ ${#pids[@]} == 1 ]]
pid=${pids[0]}
[[ $(readlink -e /proc/$pid/exe) == "$old" ]]
grep -q 'session-.*\.scope' /proc/$pid/cgroup
mapfile -d '' -t args < /proc/$pid/cmdline
[[ "${args[*]}" == "$old server --persist --key-dir $keys --ssh-port 22" ]]
fi
vault=$(mktemp -d /var/lib/schoolboy/upgrade-backups/standalone.XXXXXXXX)
cp -a "$old" "$vault/iroh-ssh"
tar -cpf "$vault/keys.tar" -C "$home/.config" iroh-ssh
snapshot(){ find "$keys" -type f -print0 | sort -z | xargs -0 -r sha256sum; }
before=$(snapshot)
identity(){ runuser -u schoolboy -- "$1" info --key-dir "$keys" | grep -oE '@[a-f0-9]{64}' | sort -u; }
id_before=$(identity "$old")
[[ -n $id_before ]]
stage=$(mktemp "$home/.local/bin/.iroh.XXXXXXXX")
install -o schoolboy -g "$(id -gn schoolboy)" -m 755 iroh-ssh "$stage"
[[ $(identity "$stage") == "$id_before" && $(snapshot) == "$before" ]]
start(){ runuser -u schoolboy -- bash -c 'cd "$HOME"; nohup "$@" </dev/null >>"$HOME/.config/iroh-server.log" 2>&1 &' bash "${args[@]}" 9>&-; }
stop(){ kill -TERM "$1"; for i in {1..30}; do [[ ! -e /proc/$1 ]] && return 0; sleep 1; done; return 1; }
armed=0
cleanup(){ rc=$?; trap - EXIT; rm -f "$stage"; if ((armed)); then
  echo "Upgrade failed; restoring backup $vault"
  mapfile -t live < <(pgrep -u schoolboy -x iroh-ssh || true)
  for p in "${live[@]}"; do [[ $(readlink /proc/$p/exe) == "$old" ]] && stop "$p" || exit 1; done
  cp -a "$vault/iroh-ssh" "$old"
  tar -xpf "$vault/keys.tar" -C "$home/.config"
  start || { echo "ROLLBACK FAILED: cannot start Iroh"; exit 1; }
  sleep 5
  pgrep -u schoolboy -x iroh-ssh >/dev/null && [[ $(identity "$old") == "$id_before" && $(snapshot) == "$before" ]] || { echo "ROLLBACK FAILED: verification"; exit 1; }
  echo "ROLLBACK PASS"
fi; exit "$rc"; }
trap cleanup EXIT
if [[ $mode != recover ]]; then stop "$pid"; fi
armed=1
mv -f "$stage" "$old"
start
sleep 5
pgrep -u schoolboy -x iroh-ssh >/dev/null
[[ $(identity "$old") == "$id_before" && $(snapshot) == "$before" ]]
armed=0
echo "PASS: Iroh identity and key hashes unchanged; backup $vault"
