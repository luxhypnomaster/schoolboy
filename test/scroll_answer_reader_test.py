"""Hermetic test of the embedded read-only Python command; no real tmux."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SOURCE = (Path(__file__).parent.parent/'lib/scroll/answer.dart').read_text()
CODE = SOURCE.split("r'''", 1)[1].split("'''", 1)[0].split('\ntry:\n    result = read_answer()', 1)[0]

class ReaderTest(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.addCleanup(self.home.cleanup)
        self.file = Path(self.home.name)/'.local/state/scroll/answers-v1/100-2.json'
        self.file.parent.mkdir(parents=True)
        self.value = {'version': 1, 'server': '100', 'pane': '%2', 'pid': 123,
                      'start': '91', 'status': 'ready', 'text': 'Часть 5/5 завершена',
                      'answeredAt': '2026-12-22T08:30:00Z'}
        self.ns = {}
        exec(CODE, self.ns)
        self.ns['pane'] = lambda: ['100', '%2', '120']
        self.ns['proc'] = lambda pid: (120, '91', 123, 123)
        hp = patch.object(Path, 'home', return_value=Path(self.home.name))
        hp.start(); self.addCleanup(hp.stop)
        original = Path.read_bytes
        bp = patch.object(Path, 'read_bytes', lambda p: b'TMUX_PANE=%2\0' if str(p) == '/proc/123/environ' else original(p))
        bp.start(); self.addCleanup(bp.stop)

    def write(self, **changes):
        self.file.write_text(json.dumps({**self.value, **changes}))
        self.file.chmod(0o600)

    def test_ready_and_status(self):
        self.write()
        self.assertEqual(self.ns['read_answer']()['text'], self.value['text'])
        self.write(status='running')
        self.assertEqual(self.ns['read_answer'](), {'version': 1, 'status': 'running'})

    def test_wrong_pane_and_reused_pid(self):
        self.write(pane='%3')
        with self.assertRaises(ValueError): self.ns['read_answer']()
        self.write(start='90')
        with self.assertRaises(ValueError): self.ns['read_answer']()

    def test_not_foreground_and_permissions(self):
        self.write()
        self.ns['proc'] = lambda pid: (120, '91', 123, 124)
        with self.assertRaises(ValueError): self.ns['read_answer']()
        self.file.chmod(0o644)
        with self.assertRaises(ValueError): self.ns['read_answer']()

    def test_no_file_or_symlink(self):
        with self.assertRaises(FileNotFoundError): self.ns['read_answer']()
        self.file.symlink_to('/dev/null')
        with self.assertRaises(OSError): self.ns['read_answer']()

if __name__ == '__main__':
    unittest.main()
