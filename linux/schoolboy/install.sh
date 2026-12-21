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

install -d -m 755 /usr/local/libexec/schoolboy /usr/local/bin \
  /usr/local/share/applications /usr/local/share/icons/hicolor/512x512/apps
install -m 755 schoolboy-pair schoolboy-pair-wire /usr/local/libexec/schoolboy/
install -m 755 schoolboy /usr/local/bin/schoolboy
ln -sfn /usr/local/libexec/schoolboy/schoolboy-pair /usr/local/bin/schoolboy-pair
install -m 644 schoolboy.desktop /usr/local/share/applications/schoolboy.desktop
install -m 644 schoolboy.png /usr/local/share/icons/hicolor/512x512/apps/schoolboy.png
# Normalize only shortcuts explicitly named Schoolboy; preserve unrelated launchers.
if [[ -n ${SUDO_USER:-} && $SUDO_USER != root ]]; then
  userhome=$(getent passwd "$SUDO_USER" | cut -d: -f6)
  [[ $userhome == /* && -d $userhome ]]
  runuser -u "$SUDO_USER" -- python3 - "$userhome" <<'PY'
import pathlib, sys, shutil, os
home = pathlib.Path(sys.argv[1])
desktop = home / "Desktop"
config = home / ".config/user-dirs.dirs"
if config.is_file():
    for line in config.read_text().splitlines():
        if line.startswith("XDG_DESKTOP_DIR="):
            candidate = pathlib.Path(line.split("=",1)[1].strip('"').replace("$HOME", str(home)))
            if candidate.is_absolute() and candidate.is_relative_to(home):
                desktop = candidate
source = pathlib.Path("/usr/local/share/applications/schoolboy.desktop")
backup = home / ".local/share/schoolboy/shortcut-backups"
for directory in (desktop, home / ".local/share/applications"):
    if not directory.is_dir():
        continue
    for p in directory.glob("*.desktop"):
        if p.is_symlink() or not p.is_file():
            continue
        lines = p.read_text(errors="replace").splitlines()
        if not any(x in ("Name=Школьник", "Name=Schoolboy") for x in lines):
            continue
        backup.mkdir(parents=True, exist_ok=True, mode=0o700)
        import tempfile
        with tempfile.NamedTemporaryFile(dir=backup, prefix=p.name+".", delete=False) as f:
            f.write(p.read_bytes())
        if directory == desktop:
            shutil.copyfile(source, p)
            p.chmod(0o755)
        else:
            p.unlink()
PY
fi
cmp -s schoolboy /usr/local/bin/schoolboy
grep -Fq '6. Полная остановка' /usr/local/bin/schoolboy
command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -f /usr/local/share/icons/hicolor 2>/dev/null || true
printf 'Комплект установлен. Откройте «Школьник» в меню Xfce.\n'
