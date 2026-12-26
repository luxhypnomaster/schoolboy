#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID == 0 && $(uname -m) == x86_64 ]]
cd "$(dirname "$0")"
grep -Eq '^[0-9a-f]{64}  student-pair-wire$' SHA256SUMS || { echo "Use the CI-built Student installer package (pair wire checksum required)"; exit 1; }
sha256sum --strict -c SHA256SUMS
install -d -m 755 /var/log/student
exec > >(tee -a "$(mktemp /var/log/student/install.XXXXXXXX.log)") 2>&1
for cmd in python3 qrencode tmux ssh-keyscan curl flock systemctl ollama; do
  command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd"; exit 1; }
done
# Reuse provisioned Student runtime; never download or overwrite agent data.
test -f student.png
test -s student-pair-wire
getent passwd student >/dev/null || { echo "Provisioned Student account required"; exit 1; }
home=$(getent passwd student | cut -d: -f6)
[[ $home == /home/student ]]
# Require the already provisioned runtime rather than copying or downloading it.
# Existing Student runtime and credentials are left intact.
for part in .pi/agent/bin/pi .local/bin/iroh-ssh; do
  [[ -x "$home/$part" ]] || { echo "Existing Student runtime missing: $part"; exit 1; }
done
runuser -u student -- env HOME="$home" "$home/.pi/agent/bin/pi" --version
ollama show student96:latest >/dev/null
runuser -u student -- env HOME="$home" test -f "$home/.pi/agent/models.json"
# Do not replace a live standalone endpoint or its identity.
if pgrep -u student -x iroh-ssh >/dev/null && ! systemctl is-active --quiet student-iroh.service; then
  echo "Existing standalone Student transport detected; refusing migration"; exit 1
fi
if [[ -f /etc/systemd/system/student-iroh.service ]]; then
  cmp -s student-iroh.service /etc/systemd/system/student-iroh.service || { echo "Existing Student unit differs; refusing identity migration"; exit 1; }
fi
runuser -u student -- env HOME="$home" install -d -m 700 "$home/.config/student/iroh"
bash install.sh
if [[ ! -f /etc/systemd/system/student-iroh.service ]]; then
  install -m 644 student-iroh.service /etc/systemd/system/student-iroh.service
  systemctl daemon-reload
fi
systemctl enable student-iroh.service
if ! systemctl is-active --quiet student-iroh.service; then
  systemctl start student-iroh.service
fi
echo "Student launcher installed; existing active Iroh not restarted."
