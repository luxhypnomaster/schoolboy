#!/usr/bin/env bash
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/xdpyinfo" <<'MOCK'
#!/bin/bash
printf '  dimensions:    %s pixels\n' "$DISPLAY_SIZE"
MOCK
cat > "$tmp/xfce4-terminal" <<'MOCK'
#!/bin/bash
printf '%s\n' "$@"
MOCK
chmod +x "$tmp/"*
export PATH="$tmp:$PATH"
dir=$(dirname "$0")
large=$(DISPLAY_SIZE=1920x1440 bash "$dir/agent-terminal" student)
grep -Fx -- --geometry=120x60 <<< "$large"
! grep -Fx -- --maximize <<< "$large"
grep -Fx /usr/local/bin/student <<< "$large"
small=$(DISPLAY_SIZE=1366x768 bash "$dir/agent-terminal" schoolboy)
grep -Fx -- --maximize <<< "$small"
grep -Fx /usr/local/bin/schoolboy <<< "$small"

attach=$(DISPLAY_SIZE=1366x768 bash "$dir/agent-terminal" student --attach)
grep -Fx -- --disable-server <<< "$attach"
grep -Fx -- --title="Студент — PI" <<< "$attach"
grep -Fx attach <<< "$attach"
python3 - "$dir/student" <<'PY'
import sys
s=open(sys.argv[1]).read().split('print_status\nwhile true; do',1)[1]
assert '--agent-enter' not in s and '--agent-attach' not in s
assert '--agent-start && open_agent_window' in s
p=s.split('    2)',1)[1].split('    3)',1)[0]
assert p.index('--agent-start') < p.index('if as_student "$pair"')
assert '--agent-restart && open_agent_window' in s
PY
