#!/usr/bin/env bash
set -euo pipefail

account=student
session=student
bindir=/usr/local/bin
pair=/usr/local/bin/student-pair

as_student() {
  if [[ $(id -un) == "$account" ]]; then
    "$@"
  else
    sudo -u "$account" -H -- "$@"
  fi
}

unit_for() {
  local unit
  for unit in "$@"; do
    if [[ $(timeout 4s systemctl show "$unit" -p LoadState --value 2>/dev/null) == loaded ]]; then
      printf '%s\n' "$unit"
      return 0
    fi
  done
  return 1
}

show_unit() {
  local label=$1 unit=$2 state enabled
  if [[ -z "$unit" ]]; then
    printf '%s — unit не найден.\n' "$label"
    return
  fi
  state=$(timeout 4s systemctl is-active "$unit" 2>/dev/null || true)
  enabled=$(timeout 4s systemctl is-enabled "$unit" 2>/dev/null || true)
  printf '%s — %s, автозапуск %s (%s).\n' "$label" "${state:-недоступно}" "${enabled:-неизвестно}" "$unit"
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
  local fresh_dir="" model=student96:latest unit state loaded attempt
  install -d -m 700 "$config"
  exec 9>"$config/student-start.lock"
  flock -w 100 9 || { printf 'Не удалось получить блокировку запуска.\n' >&2; return 1; }
  if [[ $action == restart ]]; then
    pi="$HOME/.pi/agent/bin/pi"
    [[ -x "$pi" ]] || { printf 'Pi не найден: %s\n' "$pi" >&2; return 1; }
    local help
    help=$(timeout 15s "$pi" --help) || return 1
    [[ $help == *--session-dir* ]] || { printf 'Pi не поддерживает отдельный каталог истории.\n' >&2; return 1; }
    install -d -m 700 "$HOME/.pi/agent/student-history"
    fresh_dir=$(mktemp -d "$HOME/.pi/agent/student-history/session.XXXXXXXX") || return 1
  fi
  if [[ $action == unload ]]; then
    for unit in student.service student-pi.service; do
      state=$(systemctl show "$unit" -p LoadState --value 2>/dev/null || true)
      if [[ $state == loaded ]]; then
        timeout 35s sudo -n systemctl stop "$unit" || return 1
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
    if [[ $action != restart ]]; then
    for start in "${STUDENT_START_SCRIPT:-$HOME/student-start.sh}" \
      "$HOME/bin/student-start.sh" "$HOME/.local/bin/student-start.sh"; do
      if [[ -f "$start" && -O "$start" ]]; then
        timeout 90s bash "$start" 9>&- || printf 'Внешний скрипт запуска завершился с ошибкой.\n' >&2
        break
      fi
    done
    fi
    if ! tmux has-session -t "=$session" 2>/dev/null; then
      pi="$HOME/.pi/agent/bin/pi"
      [[ -x "$pi" ]] || { printf 'Pi не найден: %s\n' "$pi" >&2; return 1; }
      local -a args=(--provider ollama --model student96:latest)
      if [[ -n $fresh_dir ]]; then args+=(--session-dir "$fresh_dir"); fi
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
    as_student "$bindir/student" "--agent-$1"
    exit
    ;;
  '') ;;
  *) printf 'Использование: student [start|stop|restart|status|unload]\n' >&2; exit 2 ;;
esac

ssh_unit=$(unit_for ssh.service sshd.service || true)
iroh_unit=$(unit_for student-iroh.service || true)
ollama_unit=$(unit_for ollama.service || true)
pi_unit=$(unit_for student.service student-pi.service || true)

print_status() {
  show_unit Ollama "$ollama_unit"
  if curl --noproxy '*' -fsS --connect-timeout 2 --max-time 4 http://127.0.0.1:11434/api/version >/dev/null 2>&1; then
    printf 'Ollama — локальный API отвечает.\n'
  fi
  show_unit SSH "$ssh_unit"
  if pgrep -u "$account" -x iroh-ssh >/dev/null; then
    printf "Iroh — процесс работает (PID %s).\n" "$(pgrep -u "$account" -x iroh-ssh | paste -sd,)"
    [[ -z "$iroh_unit" ]] || show_unit Iroh "$iroh_unit"
  else
    printf "Iroh — процесс не обнаружен.\n"
    [[ -z "$iroh_unit" ]] || show_unit Iroh "$iroh_unit"
  fi
  if [[ -n "$pi_unit" ]]; then show_unit 'Автозапуск Pi' "$pi_unit"; fi
  if [[ $(id -un) == "$account" ]]; then
    agent_status
  elif sudo -n -u "$account" -H -- "$bindir/student" --agent-status 2>/dev/null; then
    :
  else
    printf 'Pi/tmux — для проверки нужен штатный вход под student.\n'
  fi
}

start_existing() {
  local unit
  for unit in "$@"; do
    [[ -n "$unit" ]] || continue
    local state
    state=$(timeout 4s systemctl is-active "$unit" 2>/dev/null || true)
    case "$state" in
      active|activating) ;;
      inactive|failed)
        printf 'Запуск существующего unit %s.\n' "$unit"
        timeout 35s sudo -n systemctl start "$unit" ||
          printf 'Unit %s не запущен. Проверьте штатную авторизацию и журнал.\n' "$unit" >&2
        ;;
    esac
  done
}

print_status
while true; do
  printf '\n1. Открыть терминал Студента\n2. QR-код сопряжения\n3. Диагностика подключения\n4. Перезапуск (обнуление контекста)\n5. Остановить Студента\n6. Полная остановка и освобождение памяти\n0. Закрыть терминал\n> '
  read -r selection || break
  case "$selection" in
    1)
      start_existing "$ollama_unit" "$ssh_unit" "$iroh_unit"
      as_student "$bindir/student" --agent-enter || true
      ;;
    2)
      start_existing "$ssh_unit" "$iroh_unit"
      if as_student "$pair"; then
        printf '\nСопряжение завершено.\n'
      else
        rc=$?
        printf '\nОшибка сопряжения (код %s).\n' "$rc" >&2
      fi
      read -r -p "Нажмите Enter для возврата в меню: " _ || true
      ;;
    3)
      print_status
      as_student "$pair" --diagnose || true
      ;;
    4|5)
      read -r -p "Прервать текущую работу агента? История останется на диске. [y/N] " confirm || continue
      case "$confirm" in
        y|Y|д|Д)
          if [[ $selection == 4 ]]; then
            as_student "$bindir/student" --agent-restart && as_student "$bindir/student" --agent-enter || true
          else
            as_student "$bindir/student" --agent-stop || true
          fi
          ;;
      esac
      ;;
    6)
      as_student "$bindir/student" --agent-unload || printf "Полная остановка не подтверждена.\n" >&2
      ;;
    0) break ;;
    *) printf 'Выберите пункт от 0 до 6.\n' ;;
  esac
done
