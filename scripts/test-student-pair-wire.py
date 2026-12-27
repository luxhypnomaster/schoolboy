#!/usr/bin/env python3
"""Exercise the actual Iroh bridge against the registration endpoint."""
import base64
import os
from pathlib import Path
import runpy
import selectors
import socket
import stat
import subprocess
import sys
import tempfile
import time

root = Path(__file__).resolve().parents[1]
pair = runpy.run_path(str(root / "linux/student/student-pair"))
token = "A" * 43
key = "ssh-ed25519 " + base64.b64encode(pair["SSH_PREFIX"] + bytes(range(32))).decode()
other = "ssh-ed25519 " + base64.b64encode(pair["SSH_PREFIX"] + bytes(reversed(range(32)))).decode()


def ready(process, seconds):
    with selectors.DefaultSelector() as selector:
        selector.register(process.stdout, selectors.EVENT_READ)
        if not selector.select(seconds):
            raise TimeoutError("pairing process did not become ready")
        return process.stdout.readline(256).decode().strip()


def request(port, secret, public):
    with socket.create_connection(("127.0.0.1", port), timeout=15) as peer:
        peer.settimeout(22)
        peer.sendall(f"{secret}\n{public}\n".encode())
        return peer.makefile("rb").readline(16)


def main(wire, client):
    scratch = Path(os.environ.get("RUNNER_TEMP", root / "build"))
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch) as name:
        home = Path(name)
        ssh = home / ".ssh"
        ssh.mkdir(mode=0o700)
        auth = ssh / "authorized_keys"
        original = f'restrict,command="test fixture" {other} existing\n'.encode()
        auth.write_bytes(original)

        with subprocess.Popen([wire, "--student"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, bufsize=0) as server:
            try:
                server.stdin.write(f"{token}\n".encode())
                endpoint = ready(server, 35).removeprefix("ENDPOINT ")
                assert pair["HEX_ID"].fullmatch(endpoint)
                time.sleep(3)
                with subprocess.Popen([client, endpoint], stdout=subprocess.PIPE,
                                      stderr=subprocess.DEVNULL, bufsize=0) as tunnel:
                    try:
                        port = int(ready(tunnel, 20))
                        assert request(port, "B" * 43, key) == b"NO\n"
                        assert request(port, token, "ssh-rsa bogus") == b"NO\n"
                        assert auth.read_bytes() == original
                        with socket.create_connection(("127.0.0.1", port), timeout=15) as peer:
                            peer.settimeout(22)
                            peer.sendall(f"{token}\n{key}\n".encode())
                            registered = ready(server, 22)
                            assert registered == f"KEY {key}"
                            pair["register_key"](home, registered.removeprefix("KEY "))
                            server.stdin.write(b"OK\n")
                            assert peer.makefile("rb").readline(16) == b"OK\n"
                        assert server.wait(timeout=10) == 0
                        try:
                            replay = request(port, token, key)
                        except OSError:
                            replay = b""
                        assert replay != b"OK\n"
                    finally:
                        tunnel.terminate()
                        tunnel.wait(timeout=5)
            finally:
                if server.poll() is None:
                    server.terminate()
                    server.wait(timeout=5)

        after = auth.read_bytes()
        assert after == original + f"{key} student-scroll\n".encode()
        pair["register_key"](home, key)
        assert auth.read_bytes() == after
        assert stat.S_IMODE(ssh.stat().st_mode) == 0o700
        assert stat.S_IMODE(auth.stat().st_mode) == 0o600
        print("Iroh pairing: wrong secret and malformed key rejected; atomic registration, idempotency, permissions and replay refusal PASS")


if __name__ == "__main__":
    main(*(str(Path(item).resolve()) for item in sys.argv[1:]))
