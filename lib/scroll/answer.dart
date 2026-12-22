import 'dart:convert';

/// Separate semantic answer from the active Pi session. No terminal parsing.
class ScrollAnswer {
  const ScrollAnswer(this.status, {this.text, this.answeredAt});
  final String status;
  final String? text;
  final String? answeredAt;

  static const statuses = {
    'ready', 'running', 'no_answer', 'incomplete', 'too_large', 'unavailable',
  };

  factory ScrollAnswer.decode(String raw) {
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> || value['version'] != 1 ||
        !statuses.contains(value['status'])) {
      throw const FormatException('Unknown answer protocol');
    }
    final status = value['status'] as String;
    if (status != 'ready') return ScrollAnswer(status);
    final text = value['text'];
    if (text is! String || text.trim().isEmpty ||
        utf8.encode(text).length > 512 * 1024) {
      throw const FormatException('Invalid answer text');
    }
    final timestamp = value['answeredAt'];
    return ScrollAnswer(status, text: text,
      answeredAt: timestamp is String ? timestamp : null);
  }

  String get label => switch (status) {
    'ready' => 'Последний завершённый ответ',
    'running' => 'Школьник работает. Итоговый ответ ещё не готов.',
    'no_answer' => 'В текущей сессии нет завершённого ответа.',
    'incomplete' => 'Ответ не завершён или был прерван.',
    'too_large' => 'Ответ превышает лимит 512 КиБ. Используйте историю/файл.',
    _ => 'Источник ответа недоступен. Проверьте расширение Pi и подключение.',
  };
}

/// A fixed read-only command run over a separate SSH exec channel. Validate
/// the record against the actual tmux server, pane, process and start time.
/// Never read a different pane or select the newest unrelated session file.
String scrollAnswerCommand(String target) {
  if (!RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(target)) {
    throw const FormatException('Invalid tmux name');
  }
  String quote(String s) => "'${s.replaceAll("'", "'\"'\"'")}'";
  return 'python3 -c ${quote(scrollAnswerReader)} ${quote(target)}';
}

const scrollAnswerReader = r'''
import json, os, re, stat, subprocess, sys
from pathlib import Path

def pane():
    raw = subprocess.check_output(
        ['tmux','display-message','-p','-t','='+sys.argv[1]+':',
         '#{pid} #{pane_id} #{pane_pid}'], timeout=3, text=True).strip()
    if not re.fullmatch(r'\d+ %\d+ \d+', raw):
        raise ValueError('pane')
    return raw.split()

def proc(pid):
    raw = Path('/proc/%d/stat' % pid).read_text()
    fields = raw[raw.rfind(')')+2:].split()
    return int(fields[1]), fields[19], int(fields[2]), int(fields[5])

def read_answer():
    server, p, root = pane()
    path = Path.home()/'.local/state/scroll/answers-v1'/(server+'-'+p[1:]+'.json')
    # No symlink, same owner, regular file only; limit before parsing.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb') as f:
        info_file = os.fstat(f.fileno())
        if not stat.S_ISREG(info_file.st_mode) or info_file.st_uid != os.getuid() or info_file.st_mode & 0o077:
            raise ValueError('file')
        raw = f.read(4*1024*1024+1)
        if len(raw) > 4*1024*1024:
            raise ValueError('size')
    result = json.loads(raw)
    if result.get('version') != 1 or result.get('server') != server or result.get('pane') != p:
        raise ValueError('identity')
    pid = int(result['pid'])
    info = proc(pid)
    if pid < 2 or info[1] != result['start'] or info[2] != info[3]:
        raise ValueError('pid')
    env = Path('/proc/%d/environ' % pid).read_bytes().split(b'\0')
    if ('TMUX_PANE='+p).encode() not in env:
        raise ValueError('process pane')
    cur = pid
    for _ in range(128):
        if cur == int(root):
            break
        if cur <= 1:
            raise ValueError('process tree')
        cur = proc(cur)[0]
    else:
        raise ValueError('process tree')
    latest = path.stat(follow_symlinks=False)
    if (latest.st_dev, latest.st_ino) != (info_file.st_dev, info_file.st_ino):
        raise ValueError('record changed')
    if pane() != [server, p, root] or proc(pid)[1:] != info[1:]:
        raise ValueError('pane changed')
    if result.get('status') not in ('ready','running','no_answer','incomplete','too_large','unavailable'):
        raise ValueError('status')
    clean = {'version': 1, 'status': result['status']}
    if result['status'] == 'ready':
        text = result.get('text')
        if not isinstance(text, str) or not text.strip() or len(text.encode()) > 512*1024:
            raise ValueError('text')
        clean['text'] = text
        clean['answeredAt'] = result.get('answeredAt')
    return clean

try:
    result = read_answer()
except Exception:
    result = {'version': 1, 'status': 'unavailable'}
print(json.dumps(result, ensure_ascii=False))
''';
