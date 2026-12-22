#!/usr/bin/env bash
set -euo pipefail

account=schoolboy
session=student
bindir=/usr/local/bin


as_schoolboy() {
  if [[ $(id -un) == "$account" ]]; then
    "$@"
  else
    sudo -u "$account" -H -- "$@"
  fi
}

agent_status() {
  if timeout 4s tmux has-session -t "=$session" 2>/dev/null; then
    tmux list-panes -t "=$session:" -F 'Pi/tmux — сессия #{session_name}, активный процесс #{pane_current_command}' \
      -f '#{pane_active}' 2>/dev/null || printf 'tmux — сессия %s существует.\n' "$session"
  else
    printf 'Pi/tmux — сессия %s не найдена.\n' "$session"
  fi
}

agent_lifecycle() {
  local action=$1 config="$HOME/.cache/student" start pi
  local profile="$HOME/.pi/student-agent"
  local fresh_dir="" model=gpt-oss:20b unit state loaded attempt
  [[ -f "$profile/models.json" && -f "$profile/AGENTS.md" && -f "$profile/.student-profile-verified" ]] || { printf "Student profile not verified; activation blocked.\n" >&2; return 1; }
  export PI_CODING_AGENT_DIR="$profile"
  install -d -m 700 "$config" "$profile/history"
  exec 9>"$config/student-start.lock"
  flock -w 100 9 || { printf 'Не удалось получить блокировку запуска.\n' >&2; return 1; }
  if [[ $action == restart ]]; then
    pi="$HOME/.pi/agent/bin/pi"
    [[ -x "$pi" ]] || { printf 'Pi не найден: %s\n' "$pi" >&2; return 1; }
    local help
    help=$(timeout 15s "$pi" --help) || return 1
    [[ $help == *--session-dir* ]] || { printf 'Pi не поддерживает отдельный каталог истории.\n' >&2; return 1; }
    install -d -m 700 "$profile/history"
    fresh_dir=$(mktemp -d "$profile/history/session.XXXXXXXX") || return 1
  fi
  if [[ $action == unload ]]; then
    for unit in student.service student-pi.service; do
      state=$(systemctl show "$unit" -p LoadState --value 2>/dev/null || true)
      if [[ $state == loaded ]]; then
        timeout 35s systemctl stop "$unit" || return 1
      fi
    done
    for unit in student.service student-pi.service; do
      state=$(systemctl --user show "$unit" -p LoadState --value 2>/dev/null || true)
      if [[ $state == loaded ]]; then
        timeout 35s systemctl --user stop "$unit" || return 1
      fi
    done
  fi
  if [[ $action == stop || $action == restart || $action == unload ]]; then
    if tmux has-session -t "=$session" 2>/dev/null; then
      tmux kill-session -t "=$session" || return 1
    fi
  fi
  if [[ $action == unload ]]; then
    loaded=$(timeout 15s ollama ps) || return 1
    if awk -v m="$model" 'NR>1 && $1==m {found=1} END {exit !found}' <<< "$loaded"; then
      timeout 30s ollama stop "$model" || return 1
    fi
    for ((attempt=0;attempt<15;attempt++)); do
      loaded=$(timeout 10s ollama ps) || return 1
      if ! awk -v m="$model" 'NR>1 && $1==m {found=1} END {exit !found}' <<< "$loaded"; then
        sleep 2
        loaded=$(timeout 10s ollama ps) || return 1
        if ! awk -v m="$model" 'NR>1 && $1==m {found=1} END {exit !found}' <<< "$loaded" && ! tmux has-session -t "=$session" 2>/dev/null; then
          printf "%s\nМодель Студента выгружена.\n" "$loaded"
          return 0
        fi
      fi
      sleep 1
    done
    printf "Не удалось подтвердить выгрузку модели.\n" >&2
    return 1
  fi
  if [[ $action != stop ]] && ! tmux has-session -t "=$session" 2>/dev/null; then
    if ! tmux has-session -t "=$session" 2>/dev/null; then
      pi="$HOME/.pi/agent/bin/pi"
      [[ -x "$pi" ]] || { printf 'Pi не найден: %s\n' "$pi" >&2; return 1; }
      local -a args=(--provider ollama --model gpt-oss:20b)
      args+=(--session-dir "${fresh_dir:-$profile/history}")
      tmux new-session -d -s "$session" -c "$HOME" "$pi" "${args[@]}" 9>&- || return 1
      sleep 1
    fi
    tmux has-session -t "=$session" 2>/dev/null || { printf 'Pi завершился при запуске.\n' >&2; return 1; }
  fi
  flock -u 9
  exec 9>&-
}

agent_enter() {
  agent_lifecycle start || return 1
  if [[ -n ${TMUX:-} ]]; then
    exec tmux switch-client -t "=$session"
  fi
  exec tmux attach-session -t "=$session"
}

case "${1:-}" in
  --agent-status|--agent-enter|--agent-start|--agent-stop|--agent-restart|--agent-unload)
    [[ $(id -un) == "$account" ]] || { printf 'Требуется пользователь %s.\n' "$account" >&2; exit 1; }
    case "$1" in
      --agent-status) agent_status ;;
      --agent-enter) agent_enter ;;
      --agent-start) agent_lifecycle start ;;
      --agent-stop) agent_lifecycle stop ;;
      --agent-unload) agent_lifecycle unload ;;
      --agent-restart) agent_lifecycle restart ;;
    esac
    exit
    ;;
  start|stop|restart|status|unload)
    as_schoolboy "$bindir/student" "--agent-$1"
    exit
    ;;
  '') printf 'Student launcher R1 — development only\n'; exit 2 ;;
  *) printf 'Использование: student [start|stop|restart|status|unload]\n' >&2; exit 2 ;;
esac

