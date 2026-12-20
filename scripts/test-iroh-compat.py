import argparse
import base64
import contextlib
import hashlib
import logging
import os
import pathlib
import re
import socket
import subprocess
import tempfile
import threading
import time

import paramiko

root = pathlib.Path(__file__).resolve().parents[1]
logging.getLogger('scroll.fixture').setLevel(logging.CRITICAL)
host_key = paramiko.RSAKey.generate(2048)
user_key = paramiko.RSAKey.generate(2048)

class Server(paramiko.ServerInterface):
    def __init__(self):
        self.exec = threading.Event()
        self.pty = False
    def get_allowed_auths(self, username):
        return 'publickey'
    def check_auth_publickey(self, username, key):
        return paramiko.AUTH_SUCCESSFUL if username == 'compat' and key == user_key else paramiko.AUTH_FAILED
    def check_channel_request(self, kind, chanid):
        return paramiko.OPEN_SUCCEEDED if kind == 'session' else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED
    def check_channel_pty_request(self, channel, term, width, height, pixelwidth, pixelheight, modes):
        self.pty = term == b'xterm-256color'
        return self.pty
    def check_channel_exec_request(self, channel, command):
        if command == b'scroll-compat-pty':
            self.exec.set()
            return True
        return False

def accept(listener):
    while True:
        try:
            sock, _ = listener.accept()
        except OSError:
            return
        def serve(connection):
            with paramiko.Transport(connection) as transport:
                transport.set_log_channel("scroll.fixture")
                transport.add_server_key(host_key)
                server = Server()
                try:
                    transport.start_server(server=server)
                except (EOFError, OSError, paramiko.SSHException):
                    return
                channel = transport.accept(20)
                if channel and server.exec.wait(15) and server.pty:
                    channel.sendall('SCROLL-PTY: Школьник\r\n'.encode())
                    channel.send_exit_status(0)
                    channel.close()
                    # Keep the transport alive for the client's channel-close acknowledgement.
                    until = time.monotonic() + 2
                    while transport.is_active() and time.monotonic() < until:
                        time.sleep(.025)
        threading.Thread(target=serve, args=(sock,), daemon=True).start()

def launch(args, name, test):
    with (test / (name + '.log')).open('wb') as log:
        proc = subprocess.Popen(args, cwd=test, stdout=log, stderr=log)
    return proc

def wait_text(name, pattern, test, seconds=15):
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        match = re.search(pattern, (test / (name + '.log')).read_text())
        if match:
            return match.group(1)
        time.sleep(.15)
    raise RuntimeError(f'{name} did not become ready')

def check(port, identity, fingerprint):
    subprocess.run(
        ['dart', 'run', str(root / 'tool' / 'scroll_ssh_probe.dart'), str(port),
         str(identity), fingerprint],
        cwd=root, check=True, timeout=70,
    )


def main(test, binary, client_path, expected_sha256=None):
    os.umask(0o077)
    expected = expected_sha256 or '6e39a6b22f14d683598600350ca642d3b67fd0b0a2f2a7b29928ad6cdf032826'
    actual = hashlib.sha256(binary.read_bytes()).hexdigest()
    if expected != actual:
        raise RuntimeError('Unexpected Linux server SHA-256')
    version = subprocess.check_output([binary, 'version'], text=True).strip()
    if version != 'iroh-ssh version 0.2.12':
        raise RuntimeError(version)
    print(f'{version}, SHA-256 {actual}', flush=True)

    identity = test / 'test-identity'
    user_key.write_private_key_file(str(identity))
    pin = 'SHA256:' + base64.b64encode(hashlib.sha256(host_key.asbytes()).digest()).decode().rstrip('=')
    with socket.socket() as listener:
        listener.bind(('127.0.0.1', 0))
        listener.listen()
        ssh_port = listener.getsockname()[1]
        threading.Thread(target=accept, args=(listener,), daemon=True).start()
        print('LAN', flush=True)
        check(ssh_port, identity, pin)
        cmd = [binary, 'server', '--ssh-port', str(ssh_port),
               '--persist', '--key-dir', str(test / 'identity')]
        processes = []
        try:
            server = launch(cmd, 'server', test)
            processes.append(server)
            endpoint = wait_text('server', r'@([a-f0-9]{64})', test)
            server.terminate()
            server.wait(10)
            server = launch(cmd, 'server', test)
            processes.append(server)
            if endpoint != wait_text('server', r'@([a-f0-9]{64})', test):
                raise RuntimeError('Endpoint ID changed after restart')
            print('0.2.12 persisted Endpoint ID after restart PASS', flush=True)

            # Allow the server time to publish its address before connecting.
            time.sleep(8)
            client = launch([client_path, endpoint], 'client', test)
            processes.append(client)
            local_proxy = int(wait_text('client', r'(?m)^([0-9]+)$', test))
            print('Iroh 1.3.0 → Linux 0.2.12, standard relays', flush=True)
            check(local_proxy, identity, pin)
        finally:
            for process in reversed(processes):
                if process.poll() is None:
                    process.terminate()
                with contextlib.suppress(subprocess.TimeoutExpired):
                    process.wait(3)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('server', type=pathlib.Path)
    parser.add_argument('client', type=pathlib.Path)
    parser.add_argument('--expected-sha256')
    args = parser.parse_args()
    scratch = pathlib.Path(os.environ.get('RUNNER_TEMP', root / 'build'))
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='scroll-compat-', dir=scratch) as name:
        main(pathlib.Path(name), args.server.resolve(), args.client.resolve(), args.expected_sha256)
