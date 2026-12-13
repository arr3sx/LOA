#!/usr/bin/env python3
"""A local PAM broker: authenticate only the session UID, never execute commands."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import ctypes as C
import os
from pathlib import Path
import socket
import stat
import struct
import sys
import threading

SOCKET = '/run/loa/auth.sock'
LIMIT = 512


class Message(C.Structure):
    _fields_ = [('style', C.c_int), ('text', C.c_char_p)]


class Response(C.Structure):
    _fields_ = [('text', C.c_void_p), ('code', C.c_int)]


Callback = C.CFUNCTYPE(C.c_int, C.c_int, C.POINTER(C.POINTER(Message)),
                      C.POINTER(C.POINTER(Response)), C.c_void_p)


class Conversation(C.Structure):
    _fields_ = [('callback', Callback), ('data', C.c_void_p)]


def authenticate(username, password):
    """Use the distro's authentication and account policies in a privileged worker."""
    libc = C.CDLL(None)
    libc.calloc.argtypes = (C.c_size_t, C.c_size_t)
    libc.calloc.restype = C.c_void_p
    libc.strdup.argtypes = (C.c_char_p,)
    libc.strdup.restype = C.c_void_p

    @Callback
    def conversation(count, messages, responses, context):
        if not 0 < count <= 32:
            return 5
        allocation = libc.calloc(count, C.sizeof(Response))
        if not allocation:
            return 5
        values = C.cast(allocation, C.POINTER(Response))
        for index in range(count):
            style = messages[index].contents.style
            if style in (1, 2):
                values[index].text = libc.strdup(password if style == 1 else username.encode())
        responses[0] = values
        return 0

    pam = C.CDLL('libpam.so.0')
    pam.pam_start.argtypes = (C.c_char_p, C.c_char_p, C.POINTER(Conversation), C.POINTER(C.c_void_p))
    for method in ('pam_authenticate', 'pam_acct_mgmt', 'pam_end'):
        getattr(pam, method).argtypes = (C.c_void_p, C.c_int)
    handle = C.c_void_p()
    adapter = Conversation(conversation, None)
    result = pam.pam_start(b'loa-auth', username.encode(), C.byref(adapter), C.byref(handle))
    if result:
        return False
    try:
        result = pam.pam_authenticate(handle, 1)
        if result == 0:
            result = pam.pam_acct_mgmt(handle, 0x8000)
        return result == 0
    finally:
        pam.pam_end(handle, result)


def receive_exact(connection, count):
    data = bytearray()
    while len(data) < count:
        part = connection.recv(count - len(data))
        if not part:
            raise ValueError('Incomplete authentication request')
        data.extend(part)
    return data


def handle(connection, account):
    with connection:
        connection.settimeout(5)
        secret = bytearray()
        try:
            _, uid, _ = struct.unpack('3i', connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
            if uid != account.pw_uid:
                return
            size = struct.unpack('!H', receive_exact(connection, 2))[0]
            if not 0 < size <= LIMIT:
                return
            secret = receive_exact(connection, size)
            if 0 in secret:
                return
            result = authenticate(account.pw_name, bytes(secret))
            connection.sendall(b'1' if result else b'0')
        except (OSError, ValueError):
            return
        finally:
            secret[:] = b'\0' * len(secret)


def client():
    password = bytearray(sys.stdin.buffer.read(LIMIT + 2).rstrip(b'\0'))
    try:
        if not 0 < len(password) <= LIMIT or 0 in password:
            return 1
        with socket.socket(socket.AF_UNIX) as connection:
            connection.settimeout(15)
            connection.connect(SOCKET)
            connection.sendall(struct.pack('!H', len(password)) + password)
            return 0 if connection.recv(1) == b'1' else 1
    except OSError:
        return 1
    finally:
        password[:] = b'\0' * len(password)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--client', action='store_true')
    parser.add_argument('--user', default='loa')
    args = parser.parse_args()
    if args.client:
        return client()
    if os.geteuid() != 0:
        parser.error('The PAM broker must be started by the root session supervisor')
    import pwd
    account = pwd.getpwnam(args.user)
    if account.pw_uid == 0:
        parser.error('The session account must not be root')
    path = Path(SOCKET)
    path.parent.mkdir(exist_ok=True)
    os.chown(path.parent, 0, account.pw_gid)
    os.chmod(path.parent, 0o750)
    if path.exists():
        if not stat.S_ISSOCK(path.lstat().st_mode):
            parser.error('Authentication socket path is occupied by a non-socket')
        path.unlink()
    with socket.socket(socket.AF_UNIX) as listener, ThreadPoolExecutor(max_workers=2) as workers:
        listener.bind(SOCKET)
        os.chown(SOCKET, 0, account.pw_gid)
        os.chmod(SOCKET, 0o660)
        listener.listen(2)
        slots = threading.BoundedSemaphore(2)
        def serve(connection):
            try:
                handle(connection, account)
            finally:
                slots.release()
        while True:
            slots.acquire()
            connection, _ = listener.accept()
            workers.submit(serve, connection)


if __name__ == '__main__':
    sys.exit(main())
