import importlib.machinery
import importlib.util
import base64
import unittest
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("pair", str(Path(__file__).with_name("student-pair")))
spec = importlib.util.spec_from_loader(loader.name, loader)
pair = importlib.util.module_from_spec(spec)
loader.exec_module(pair)
class PairTest(unittest.TestCase):
    def test_key(self):
        blob = pair.SSH_PREFIX + bytes(32)
        key = "ssh-ed25519 " + base64.b64encode(blob).decode()
        self.assertEqual(pair.public_blob(key), blob)
        self.assertTrue(pair.contains_key((key + " phone\n").encode(), key.split()))
    def test_invalid_key(self):
        with self.assertRaises(ValueError):
            pair.public_blob("ssh-ed25519 invalid")
    def test_session(self):
        self.assertEqual(pair.TMUX, "student")
if __name__ == "__main__":
    unittest.main()
