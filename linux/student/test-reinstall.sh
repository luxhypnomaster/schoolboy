#!/usr/bin/env bash
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted && $EUID == 0 ]]
src=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$src"/{student,student-pair,student.desktop,student-iroh.service,agent-terminal,install.sh,install-universal.sh} "$tmp/"
cd "$tmp"
# Test-only fixture, never distributed as the approved icon.
printf 'test-only icon fixture' > student.png
printf '#!/bin/sh\nexit 0\n' > student-pair-wire
sha256sum student student-pair student.desktop student-iroh.service install.sh install-universal.sh student.png agent-terminal student-pair-wire > SHA256SUMS
install -d /usr/local/libexec/schoolboy
printf '#!/bin/sh\nexit 0\n' > /usr/local/libexec/schoolboy/schoolboy-pair-wire
chmod 755 /usr/local/libexec/schoolboy/schoolboy-pair-wire
runuser -u student -- mkdir -p /home/student/.config/student/iroh /home/student/.local/bin
runuser -u student -- sh -c 'printf identity-fixture > "$HOME/.config/student/iroh/key"; printf profile-fixture > "$HOME/.pi/agent/models.json"; printf "#!/bin/sh\nexit 0\n" > "$HOME/.local/bin/iroh-ssh"; chmod 755 "$HOME/.local/bin/iroh-ssh"'
install -d "$tmp/mock"
cat > "$tmp/mock/systemctl" <<'MOCK'
#!/bin/bash
echo "$*" >> "$STUDENT_TEST_LOG"
case "$1" in is-active|enable|daemon-reload) exit 0;; *) exit 99;; esac
MOCK
printf '#!/bin/sh\nexit 0\n' > "$tmp/mock/ollama"
printf '#!/bin/sh\nexit 0\n' > "$tmp/mock/qrencode"
chmod 755 "$tmp/mock/"*
export PATH="$tmp/mock:$PATH" STUDENT_TEST_LOG="$tmp/systemctl.log"
export STUDENT_DESKTOP_USER=student
# Use actual installer with simulated service manager, not a real Iroh endpoint.
sha256sum /home/student/.config/student/iroh/key /home/student/.pi/agent/models.json /usr/local/libexec/schoolboy/schoolboy-pair-wire > "$tmp/before"
test ! -e /home/student/.ssh
bash install-universal.sh
test "$(stat -c '%U:%G:%a' /home/student/.ssh)" = student:student:700
test "$(stat -c '%U:%G:%a' /home/student/.ssh/authorized_keys)" = student:student:600
test ! -s /home/student/.ssh/authorized_keys
runuser -u student -- sh -c 'echo existing-key-fixture > "$HOME/.ssh/authorized_keys"'
sha256sum /home/student/.ssh/authorized_keys >> "$tmp/before"
bash install-universal.sh
test "$(stat -c '%U:%G:%a' /home/student/.ssh/authorized_keys)" = student:student:600
sha256sum -c "$tmp/before"
! grep -E '^(start|stop|restart) ' "$STUDENT_TEST_LOG"
cmp student /usr/local/bin/student
echo 'Reinstall preserves fixture identity and profile; active service not restarted'
