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
test -s student-pair-wire
test -s agent-terminal
getent passwd student >/dev/null

test -f student.png
# Initialize SSH storage under Student's own UID without truncating keys.
runuser -u student -- python3 - <<'PYSSH'
import os, pwd, stat
from pathlib import Path
uid = os.geteuid()
owner = pwd.getpwuid(uid)
if owner.pw_name != "student":
    raise RuntimeError("Expected student account")
directory = Path(owner.pw_dir) / ".ssh"
directory.mkdir(mode=0o700, exist_ok=True)
flags = os.O_NOFOLLOW | os.O_CLOEXEC
root = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | flags)
try:
    if os.fstat(root).st_uid != uid:
        raise RuntimeError("Invalid .ssh owner")
    os.fchmod(root, 0o700)
    fd = os.open("authorized_keys", os.O_CREAT | os.O_RDWR | os.O_NONBLOCK | flags, 0o600, dir_fd=root)
    try:
        info = os.fstat(fd)
        if info.st_uid != uid or info.st_nlink != 1 or not stat.S_ISREG(info.st_mode):
            raise RuntimeError("Invalid authorized_keys owner or type")
        os.fchmod(fd, 0o600)
    finally:
        os.close(fd)
finally:
    os.close(root)
PYSSH
install -d -m 755 /usr/local/libexec/student /usr/local/bin \
  /usr/local/share/applications /usr/local/share/icons/hicolor/512x512/apps
backup=$(mktemp -d /var/log/student-backup.XXXXXXXX)
for path in /usr/local/bin/student /usr/local/bin/agent-terminal /usr/local/libexec/student/student-pair /usr/local/libexec/student/student-pair-wire /usr/local/share/applications/student.desktop /usr/local/share/icons/hicolor/512x512/apps/student.png; do
  if [[ -f $path ]]; then cp -a --parents "$path" "$backup"; fi
done
printf 'Резервная копия файлов: %s\n' "$backup"
install -m 755 student-pair student-pair-wire /usr/local/libexec/student/
install -m 755 agent-terminal /usr/local/bin/agent-terminal
install -m 755 student /usr/local/bin/student
ln -sfn /usr/local/libexec/student/student-pair /usr/local/bin/student-pair
install -m 644 student.desktop /usr/local/share/applications/student.desktop
install -m 644 student.png /usr/local/share/icons/hicolor/512x512/apps/student.png
# Normalize only shortcuts explicitly named Student; preserve unrelated launchers.
desktop_user=${STUDENT_DESKTOP_USER:-${SUDO_USER:-}}
if [[ -n $desktop_user && $desktop_user != root ]]; then
  userhome=$(getent passwd "$desktop_user" | cut -d: -f6)
  [[ $userhome == /* && -d $userhome ]]
  runuser -u "$desktop_user" -- python3 - "$userhome" <<'PY'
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
source = pathlib.Path("/usr/local/share/applications/student.desktop")
if desktop.is_dir() and not (desktop / "student.desktop").exists() and not (desktop / "student.desktop").is_symlink():
    with (desktop / "student.desktop").open("xb") as f:
        f.write(source.read_bytes())
    (desktop / "student.desktop").chmod(0o755)
backup = home / ".local/share/student/shortcut-backups"
for directory in (desktop, home / ".local/share/applications"):
    if not directory.is_dir():
        continue
    for p in directory.glob("*.desktop"):
        if p.is_symlink() or not p.is_file():
            continue
        lines = p.read_text(errors="replace").splitlines()
        if not any(x in ("Name=Студент", "Name=Student") for x in lines):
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
cmp -s student /usr/local/bin/student
grep -Fq '6. Полная остановка' /usr/local/bin/student
command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -f /usr/local/share/icons/hicolor 2>/dev/null || true
printf 'Комплект установлен. Откройте «Студент» в меню Xfce.\n'
