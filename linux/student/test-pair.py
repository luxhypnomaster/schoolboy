import importlib.machinery
import importlib.util
import base64
import pathlib
import tempfile
import unittest
import stat

loader = importlib.machinery.SourceFileLoader("student_pair", str(pathlib.Path(__file__).with_name("student-pair")))
spec = importlib.util.spec_from_loader(loader.name, loader)
pair = importlib.util.module_from_spec(spec)
loader.exec_module(pair)

def key(n):
    return "ssh-ed25519 " + base64.b64encode(pair.SSH_PREFIX + bytes([n])*32).decode()

class PairTest(unittest.TestCase):
    def test_registration_reinstall_and_revoke(self):
        with tempfile.TemporaryDirectory() as path:
            home = pathlib.Path(path)
            a, b = key(1), key(2)
            self.assertTrue(pair.register_key(home, a))
            auth = home / ".ssh/authorized_keys"
            self.assertEqual(stat.S_IMODE(auth.stat().st_mode), 0o600)
            self.assertEqual(stat.S_IMODE(auth.parent.stat().st_mode), 0o700)
            original = auth.read_bytes()
            self.assertFalse(pair.register_key(home, a))
            self.assertEqual(auth.read_bytes(), original)
            self.assertTrue(pair.register_key(home, b))
            self.assertTrue(auth.read_bytes().startswith(original))
            self.assertEqual(len(pair.register_key(home, list_keys=True)), 2)
            pair.register_key(home, revoke=pair.fingerprint_of(a))
            self.assertEqual(pair.register_key(home, list_keys=True), [pair.fingerprint_of(b)])
            self.assertNotIn(a.encode(), auth.read_bytes())
            with self.assertRaises(ValueError):
                pair.register_key(home, "invalid")
            self.assertIn(b.encode(), auth.read_bytes())
    def test_symlink_rejected(self):
        with tempfile.TemporaryDirectory() as path:
            home = pathlib.Path(path)
            (home / ".ssh").mkdir()
            (home / "elsewhere").write_text("unchanged")
            (home / ".ssh/authorized_keys").symlink_to(home / "elsewhere")
            with self.assertRaises(OSError):
                pair.register_key(home, key(1))
            self.assertEqual((home / "elsewhere").read_text(), "unchanged")
    def test_timeout_constant(self):
        self.assertEqual(pair.PAIR_TIMEOUT, 900)

if __name__ == "__main__":
    unittest.main()
