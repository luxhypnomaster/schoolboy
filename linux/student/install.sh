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
wire=${1:-/usr/local/libexec/schoolboy/schoolboy-pair-wire}
[[ -x $wire ]] || { echo "R7 pair-wire required" >&2; exit 1; }
[[ $wire == /usr/local/libexec/schoolboy/schoolboy-pair-wire ]] || { echo "Install R7 pair-wire at its standard path first" >&2; exit 1; }
install -d -o student -g "$(id -gn student)" -m 700 "$home/.config/student/iroh"
# Transaction covers launcher files and service state, not persistent agent data.
backup=$(mktemp -d /var/tmp/student-install.XXXXXXXX)
chmod 700 "$backup"
targets=(/usr/local/bin/student /usr/local/bin/student-pair /usr/share/applications/student.desktop /etc/systemd/system/student-iroh.service)
sources=(student-lifecycle.sh student-pair student.desktop student-iroh.service)
was_active=0
was_enabled=0
systemctl is-active --quiet student-iroh.service && was_active=1
systemctl is-enabled --quiet student-iroh.service && was_enabled=1
for i in "${!targets[@]}"; do
  if [[ -e "${targets[i]}" || -L "${targets[i]}" ]]; then
    cp -a -- "${targets[i]}" "$backup/$i"
  fi
done
rollback() {
  local rc=$?
  trap - EXIT
  if (( rc != 0 )); then
    set +e
    systemctl stop student-iroh.service
    systemctl disable student-iroh.service
    for i in "${!targets[@]}"; do
      rm -f -- "${targets[i]}"
      if [[ -e "$backup/$i" || -L "$backup/$i" ]]; then
        cp -a -- "$backup/$i" "${targets[i]}"
      fi
    done
    systemctl daemon-reload
    (( was_enabled == 0 )) || systemctl enable student-iroh.service
    (( was_active == 0 )) || systemctl start student-iroh.service
    echo "Installation failed; rollback attempted. Backup: $backup" >&2
  else
    rm -rf -- "$backup"
  fi
  if [[ -n ${model_file:-} ]]; then rm -f -- "$model_file"; fi
  exit "$rc"
}
trap rollback EXIT
for i in "${!targets[@]}"; do
  mode=644
  (( i > 1 )) || mode=755
  install -m "$mode" "$src/${sources[i]}" "${targets[i]}"
done
systemctl daemon-reload
systemctl enable student-iroh.service
systemctl restart student-iroh.service
systemctl is-active --quiet student-iroh.service
sudo -u student -H /usr/local/bin/student-pair --diagnose
echo "Student installed; run student as the student account."
