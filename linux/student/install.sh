#!/usr/bin/env bash
set -euo pipefail
[[ $(id -u) == 0 ]] || { echo "Run with sudo" >&2; exit 1; }
src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
getent passwd student >/dev/null || useradd -m -s /bin/bash student
home=$(getent passwd student | cut -d: -f6)
[[ $home == /home/student ]] || exit 1
for cmd in tmux ollama python3 qrencode ssh-keyscan systemctl; do command -v "$cmd" >/dev/null || { echo "Missing $cmd" >&2; exit 1; }; done
# Reuse installed runtime only; never copy credentials, sessions or Iroh keys.
group=$(id -gn student)
install -d -o student -g "$group" -m 700 "$home/.pi/agent" "$home/.local/bin" "$home/.local/share"
for part in bin install; do
  if [[ ! -e "$home/.pi/agent/$part" ]]; then
    cp -a "/home/schoolboy/.pi/agent/$part" "$home/.pi/agent/$part"
    chown -R student:"$group" "$home/.pi/agent/$part"
  fi
done
if [[ ! -e "$home/.local/share/pi-node" ]]; then
  cp -a /home/schoolboy/.local/share/pi-node "$home/.local/share/pi-node"
  chown -R student:"$group" "$home/.local/share/pi-node"
fi
if [[ ! -e "$home/.local/bin/iroh-ssh" ]]; then
  install -o student -g "$group" -m 755 /home/schoolboy/.local/bin/iroh-ssh "$home/.local/bin/iroh-ssh"
fi
for file in "$home/.pi/agent/bin/pi" "$home/.local/bin/iroh-ssh"; do [[ -x $file ]] || { echo "Missing $file" >&2; exit 1; }; done
if ! ollama show student96:latest >/dev/null 2>&1; then
  ollama show gpt-oss:20b >/dev/null
  model_file=$(mktemp)
  trap 'rm -f "$model_file"' EXIT
  printf 'FROM gpt-oss:20b\nPARAMETER num_ctx 98304\n' > "$model_file"
  ollama create student96 -f "$model_file"
fi
if [[ ! -e "$home/.pi/agent/models.json" ]]; then
  sudo -u student -H bash -c 'umask 077; set -o noclobber; cat > "$HOME/.pi/agent/models.json"' <<'JSON'
{"providers":{"ollama":{"baseUrl":"http://localhost:11434/v1","api":"openai-completions","apiKey":"ollama","models":[{"id":"student96:latest","name":"Student","contextWindow":98304,"maxTokens":24576}]}}}
JSON
fi
sudo -u student -H "$home/.pi/agent/bin/pi" --version
wire=${1:-/usr/local/bin/schoolboy-pair-wire}
[[ -x $wire ]] || { echo "R7 pair-wire required" >&2; exit 1; }
[[ $wire == /usr/local/bin/schoolboy-pair-wire ]] || { echo "Install R7 pair-wire at its standard path first" >&2; exit 1; }
install -d -o student -g "$(id -gn student)" -m 700 "$home/.config/student/iroh"
install -m 755 "$src/student-lifecycle.sh" /usr/local/bin/student
install -m 755 "$src/student-pair" /usr/local/bin/student-pair
install -m 644 "$src/student.desktop" /usr/share/applications/student.desktop
install -m 644 "$src/student-iroh.service" /etc/systemd/system/student-iroh.service
systemctl daemon-reload
systemctl enable --now student-iroh.service
echo "Student installed; run student as the student account."
