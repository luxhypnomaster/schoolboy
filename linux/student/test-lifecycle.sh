#!/usr/bin/env bash
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted && $EUID == 0 ]]
src=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
chmod 755 "$tmp"
useradd -m -s /bin/bash student
install -m 755 "$src/student" /usr/local/bin/student
install -d -o student -g student /home/student/.pi/agent/bin
cat > /home/student/.pi/agent/bin/pi <<'PI'
#!/bin/bash
if [[ ${1:-} == --help ]]; then echo --session-dir; exit; fi
if [[ ${1:-} == --version ]]; then echo fixture; exit; fi
printf '%s\n' "$@" >> "$HOME/pi-args"
while true; do sleep 1; done
PI
chmod 755 /home/student/.pi/agent/bin/pi
chown -R student:student /home/student/.pi
as_student() { sudo -u student -H /usr/local/bin/student "$@"; }
printf '#!/bin/sh\nexit 0\n' > /usr/local/bin/ollama
chmod 755 /usr/local/bin/ollama
command -v tmux
as_student --agent-start
as_student --agent-start
test "$(sudo -u student -H tmux list-sessions -F '#{session_name}')" = student
test "$(grep -c '^student96:latest$' /home/student/pi-args)" = 1
sudo -u student -H tmux kill-session -t "=student"
for i in {1..25}; do
  [[ $(grep -c '^student96:latest$' /home/student/pi-args) == 2 ]] && break
  sleep 1
done
sudo -u student -H tmux has-session -t "=student"
as_student --agent-restart
test "$(grep -c '^student96:latest$' /home/student/pi-args)" = 3
grep -Fx -- --session-dir /home/student/pi-args
as_student --agent-stop
sleep 5
! sudo -u student -H tmux has-session -t '=student' 2>/dev/null
echo 'Lifecycle start, duplicate prevention, restart and stop passed'
