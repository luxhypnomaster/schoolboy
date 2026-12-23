#!/usr/bin/env bash
set -euo pipefail
[[ $(id -u) == 0 ]] || { echo "Run with sudo" >&2; exit 1; }
src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
getent passwd student >/dev/null || { echo "Create student account first" >&2; exit 1; }
home=$(getent passwd student | cut -d: -f6)
[[ $home == /home/student ]] || exit 1
for cmd in tmux ollama python3 qrencode ssh-keyscan systemctl; do command -v "$cmd" >/dev/null || { echo "Missing $cmd" >&2; exit 1; }; done
for file in "$home/.pi/agent/bin/pi" "$home/.local/bin/iroh-ssh"; do [[ -x $file ]] || { echo "Missing $file" >&2; exit 1; }; done
[[ -f "$home/.pi/agent/models.json" ]] || exit 1
ollama show student96:latest >/dev/null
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
