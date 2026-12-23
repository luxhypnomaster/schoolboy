#!/usr/bin/env bash
set -euo pipefail
# Run only on a disposable GitHub-hosted runner.
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted && $EUID == 0 ]]
src=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PATH="$tmp/bin:$PATH" MOCK_STATE="$tmp/state"
mkdir -p "$tmp/bin" "$MOCK_STATE"
useradd -m -s /bin/bash student
install -d -o student -g student /home/student/.pi/agent/bin /home/student/.local/bin /home/student/.local/share/pi-node /home/student/.pi/agent/install
printf '#!/bin/sh\nexit 0\n' > /home/student/.pi/agent/bin/pi
cp /home/student/.pi/agent/bin/pi /home/student/.local/bin/iroh-ssh
chmod +x /home/student/.pi/agent/bin/pi /home/student/.local/bin/iroh-ssh
echo '{"preserve":true}' > /home/student/.pi/agent/models.json
for cmd in ollama qrencode ssh-keyscan tmux; do
  printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/$cmd"
done
mkdir -p /usr/local/libexec/schoolboy
printf '#!/bin/sh\nexit 0\n' > /usr/local/libexec/schoolboy/schoolboy-pair-wire
chmod +x /usr/local/libexec/schoolboy/schoolboy-pair-wire
cat > "$tmp/bin/systemctl" <<'MOCK'
#!/usr/bin/env bash
set -eu
case "$1" in
 is-active) [[ -f "$MOCK_STATE/active" ]];;
 is-enabled) [[ -f "$MOCK_STATE/enabled" ]];;
 enable) touch "$MOCK_STATE/enabled";;
 disable) rm -f "$MOCK_STATE/enabled";;
 restart) [[ ! -f "$MOCK_STATE/fail" ]] || exit 1; touch "$MOCK_STATE/active";;
 start) touch "$MOCK_STATE/active";;
 stop) rm -f "$MOCK_STATE/active";;
 daemon-reload) :;;
 *) exit 2;;
esac
MOCK
# Substitute only the pairing diagnostic, not installer or rollback logic.
mkdir "$tmp/package"
cp "$src"/{install.sh,student-lifecycle.sh,student.desktop,student-iroh.service} "$tmp/package/"
printf '#!/bin/sh\nexit 0\n' > "$tmp/package/student-pair"
chmod +x "$tmp/bin/"*
bash "$tmp/package/install.sh"
test -f "$MOCK_STATE/active"
test -f "$MOCK_STATE/enabled"
cmp "$tmp/package/student-lifecycle.sh" /usr/local/bin/student
echo '{"preserve":true}' | cmp - /home/student/.pi/agent/models.json
bash "$tmp/package/install.sh"
# Exercise the real launcher from a non-student desktop account.
useradd -m -s /bin/bash student-test-operator
printf 'student-test-operator ALL=(student) NOPASSWD: /usr/local/bin/student --agent-status\n' > /etc/sudoers.d/student-test-operator
chmod 440 /etc/sudoers.d/student-test-operator
visudo -cf /etc/sudoers.d/student-test-operator
sudo -u student-test-operator -H /usr/local/bin/student status
cp /usr/local/bin/student "$tmp/previous"
echo '# new revision' >> "$tmp/package/student-lifecycle.sh"
touch "$MOCK_STATE/fail"
if bash "$tmp/package/install.sh"; then echo 'Expected failure'; exit 1; fi
cmp "$tmp/previous" /usr/local/bin/student
test -f "$MOCK_STATE/active"
test -f "$MOCK_STATE/enabled"
echo '{"preserve":true}' | cmp - /home/student/.pi/agent/models.json
echo 'Install, repeat install and simulated service failure rollback passed'
