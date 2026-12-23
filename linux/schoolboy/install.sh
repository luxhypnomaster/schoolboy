#!/usr/bin/env bash
set -euo pipefail

[[ $EUID == 0 ]] || { printf 'Запустите установку через sudo.\n' >&2; exit 1; }
cd "$(dirname "$0")"
case "$(uname -m)" in
  x86_64) ;;
  *) printf 'Комплект собран для Xubuntu x86_64.\n' >&2; exit 1 ;;
esac

missing=()
for command in python3 qrencode tmux ssh-keyscan curl flock; do
  command -v "$command" >/dev/null || missing+=("$command")
done
if (("${#missing[@]}")); then
  printf 'В существующей системе отсутствуют команды: %s\n' "${missing[*]}" >&2
  exit 1
fi
test -x ./schoolboy-pair-wire
getent passwd schoolboy >/dev/null
# Preserve existing configuration and running panes; new panes inherit this limit.
sudo -u schoolboy -H -- bash -c '
  set -e
  conf="$HOME/.tmux.conf"
  xdg="${XDG_CONFIG_HOME:-$HOME/.config}/tmux/tmux.conf"
  if [[ ! -f "$conf" && -f "$xdg" ]]; then conf="$xdg"; fi
  # A conditional default preserves larger user limits, including after restart.
  rule="if-shell -F \"#{<:#{history-limit},1000000}\" \"set-option -g history-limit 1000000\""
  if ! grep -Fxq "$rule" "$conf" 2>/dev/null; then
    printf "\n# Schoolboy minimum history for new panes\n%s\n" "$rule" >> "$conf"
  fi
  if tmux show-options -gv history-limit >/dev/null 2>&1; then
    limit=$(tmux show-options -gv history-limit)
    if [[ "$limit" =~ ^[0-9]+$ ]] && (( limit < 1000000 )); then
      tmux set-option -g history-limit 1000000
    fi
  fi
'

install -d -m 755 /usr/local/libexec/schoolboy /usr/local/bin \
  /usr/local/share/applications /usr/local/share/icons/hicolor/512x512/apps
install -m 755 schoolboy-pair schoolboy-pair-wire /usr/local/libexec/schoolboy/
install -m 755 schoolboy /usr/local/bin/schoolboy
ln -sfn /usr/local/libexec/schoolboy/schoolboy-pair /usr/local/bin/schoolboy-pair
install -m 644 schoolboy.desktop /usr/local/share/applications/schoolboy.desktop
install -m 644 schoolboy.png /usr/local/share/icons/hicolor/512x512/apps/schoolboy.png
# Replace the known legacy desktop shortcut, without touching account configuration.
legacy=/home/sulfi/Desktop/Schoolboy.desktop
if [[ -f "$legacy" && ! -L "$legacy" ]] && id sulfi >/dev/null 2>&1; then
  install -o sulfi -g "$(id -gn sulfi)" -m 755 schoolboy.desktop "$legacy"
fi
printf 'Комплект установлен. Откройте «Школьник» в меню Xfce.\n'
