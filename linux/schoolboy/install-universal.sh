#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID == 0 && $(uname -m) == x86_64 ]]
cd "$(dirname "$0")"
sha256sum --strict -c SHA256SUMS
install -d -m 755 /var/log/schoolboy
exec > >(tee -a "$(mktemp /var/log/schoolboy/install.XXXXXXXX.log)") 2>&1
for cmd in python3 qrencode tmux ssh-keyscan curl flock systemctl; do
  command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd"; exit 1; }
done
if ! getent passwd schoolboy >/dev/null; then
  useradd -m -s /bin/bash schoolboy
fi
home=$(getent passwd schoolboy | cut -d: -f6)
[[ $home == /* ]]
if [[ -f /usr/local/bin/schoolboy ]]; then
  mapfile -t pids < <(pgrep -u schoolboy -x iroh-ssh || true)
  if [[ ${#pids[@]} == 0 ]]; then
    bash install.sh
    if ! bash upgrade-iroh-standalone.sh "$PWD" recover; then
      echo "PARTIAL: menu updated; Iroh recovery failed"; exit 1
    fi
  elif [[ ${#pids[@]} != 1 ]]; then
    echo "Cannot uniquely identify existing Iroh"; exit 1
  elif grep -q 'session-.*\.scope' "/proc/${pids[0]}/cgroup"; then
    bash upgrade-iroh-standalone.sh "$PWD"
    bash install.sh
  else
    bash upgrade-cumulative.sh
  fi
else
  [[ ! -e "$home/.local/bin/iroh-ssh" && ! -e "$home/.config/iroh-ssh" ]] || { echo "Existing transport found; refusing clean install"; exit 1; }
  install -d -o schoolboy -g "$(id -gn schoolboy)" "$home/.local/bin"
  install -o schoolboy -g "$(id -gn schoolboy)" -m 755 iroh-ssh "$home/.local/bin/iroh-ssh"
  bash install.sh
  echo "Launcher and transport installed. Pi, Ollama and transport provisioning still required."
fi
