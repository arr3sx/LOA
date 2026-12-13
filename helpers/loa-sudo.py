#!/usr/bin/env python3
"""PAM-authenticated local sudo broker for kernels that block setuid under /data (e.g. Samsung DEFEX)."""
import argparse
import array
from concurrent.futures import ThreadPoolExecutor
import getpass
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys

SOCKET = '/run/loa/sudo.sock'
MAX_PAYLOAD = 65536
SAFE_ENV_KEYS = {
    'TERM', 'LANG', 'LC_ALL', 'LC_CTYPE', 'COLORTERM', 'DISPLAY',
    'WAYLAND_DISPLAY', 'XDG_RUNTIME_DIR', 'TZ', 'EDITOR', 'VISUAL',
}


def _send_request(sock, payload_bytes, fds):
    header = struct.pack('!I', len(payload_bytes))
    cmsg = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array('i', fds))]
    sock.sendmsg([header + payload_bytes], cmsg)


def _recv_request(sock):
    fds = array.array('i')
    data, ancdata, _, _ = sock.recvmsg(MAX_PAYLOAD + 4, socket.CMSG_SPACE(3 * fds.itemsize))
    for cmsg_level, cmsg_type, cmsg_data in ancdata:
        if cmsg_level == socket.SOL_SOCKET and cmsg_type == socket.SCM_RIGHTS:
            fds.frombytes(cmsg_data[:len(cmsg_data) - (len(cmsg_data) % fds.itemsize)])
    if len(data) < 4:
        raise ValueError('Short request')
    size = struct.unpack('!I', data[:4])[0]
    if not 0 < size <= MAX_PAYLOAD:
        raise ValueError('Invalid payload size')
    body = bytearray(data[4:])
    while len(body) < size:
        chunk = sock.recv(size - len(body))
        if not chunk:
            raise ValueError('Truncated payload')
        body.extend(chunk)
    return json.loads(body[:size].decode('utf-8')), list(fds)


def handle_client(conn, account, auth_module):
    fds = []
    try:
        conn.settimeout(10)
        _, uid, _ = struct.unpack('3i', conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        if uid != account.pw_uid:
            return
        req, fds = _recv_request(conn)
        if len(fds) != 3:
            conn.sendall(struct.pack('!i', 1))
            return
        password = req.get('password', '')
        argv = req.get('argv', [])
        cwd = req.get('cwd', '/')
        req_env = req.get('env', {})
        if not isinstance(password, str) or not isinstance(argv, list) or not argv or not all(isinstance(x, str) for x in argv):
            conn.sendall(struct.pack('!i', 1))
            return
        if not auth_module.authenticate(account.pw_name, password.encode('utf-8')):
            try:
                os.write(fds[2], b'sudo: Sorry, try again.\n')
            except OSError:
                pass
            conn.sendall(struct.pack('!i', 1))
            return
        env = {
            'PATH': '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
            'HOME': '/root',
            'USER': 'root',
            'LOGNAME': 'root',
            'SUDO_USER': account.pw_name,
            'SUDO_UID': str(account.pw_uid),
            'SUDO_GID': str(account.pw_gid),
        }
        for key in SAFE_ENV_KEYS:
            val = req_env.get(key)
            if isinstance(val, str):
                env[key] = val
        conn.settimeout(None)
        proc = subprocess.Popen(
            argv,
            stdin=fds[0],
            stdout=fds[1],
            stderr=fds[2],
            cwd=cwd if os.path.isdir(cwd) else '/root',
            env=env,
        )
        rc = proc.wait()
        conn.sendall(struct.pack('!i', rc))
    except (OSError, ValueError, json.JSONDecodeError):
        try:
            conn.sendall(struct.pack('!i', 1))
        except OSError:
            pass
    finally:
        for fd in fds:
            try:
                os.close(fd)
            except OSError:
                pass
        conn.close()


def serve(username):
    import pwd
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import auth as auth_module

    account = pwd.getpwnam(username)
    if account.pw_uid == 0:
        raise SystemExit('Refusing to broker root user')
    path = Path(SOCKET)
    path.parent.mkdir(parents=True, exist_ok=True)
    os.chown(path.parent, 0, account.pw_gid)
    os.chmod(path.parent, 0o750)
    if path.exists():
        path.unlink()
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(SOCKET)
    os.chown(SOCKET, 0, account.pw_gid)
    os.chmod(SOCKET, 0o660)
    server.listen(16)
    with ThreadPoolExecutor(max_workers=8) as pool:
        while True:
            conn, _ = server.accept()
            pool.submit(handle_client, conn, account, auth_module)


def client(args):
    if not os.path.exists(SOCKET):
        os.execv('/usr/bin/sudo', ['sudo'] + args)
    read_stdin_pw = False
    cmd = []
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == '--':
            cmd = args[i + 1:]
            break
        if arg == '-S':
            read_stdin_pw = True
            i += 1
        elif arg in ('-E', '-H', '-i', '-s'):
            i += 1
        elif arg in ('-p', '-u') and i + 1 < len(args):
            i += 2
        elif arg.startswith('-'):
            i += 1
        else:
            cmd = args[i:]
            break
    if not cmd:
        print('usage: sudo [-S] command [args...]', file=sys.stderr)
        return 1
    user = os.environ.get('USER', 'loa')
    if read_stdin_pw:
        password = sys.stdin.readline().rstrip('\r\n')
    else:
        try:
            password = getpass.getpass(f'[sudo] password for {user}: ')
        except (EOFError, KeyboardInterrupt):
            return 1
    payload = json.dumps({
        'password': password,
        'argv': cmd,
        'cwd': os.getcwd(),
        'env': {k: os.environ[k] for k in SAFE_ENV_KEYS if k in os.environ},
    }).encode('utf-8')
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
            conn.connect(SOCKET)
            _send_request(conn, payload, [0, 1, 2])
            data = conn.recv(4)
            if len(data) != 4:
                return 1
            return struct.unpack('!i', data)[0]
    except OSError as exc:
        print(f'sudo: broker unavailable: {exc}', file=sys.stderr)
        return 1


def main():
    if Path(sys.argv[0]).name == 'sudo':
        return client(sys.argv[1:])
    parser = argparse.ArgumentParser()
    parser.add_argument('--server', action='store_true')
    parser.add_argument('--client', action='store_true')
    parser.add_argument('--user', default='loa')
    args, rest = parser.parse_known_args()
    if args.server:
        serve(args.user)
        return 0
    return client(rest)


if __name__ == '__main__':
    sys.exit(main())
