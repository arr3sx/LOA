#!/usr/bin/env python3
"""Enter a normal Linux account and explicitly discard inherited capabilities."""
import argparse
import ctypes
import os
import pwd


class Header(ctypes.Structure):
    _fields_ = [('version', ctypes.c_uint32), ('pid', ctypes.c_int)]


class Capability(ctypes.Structure):
    _fields_ = [('effective', ctypes.c_uint32), ('permitted', ctypes.c_uint32),
                ('inheritable', ctypes.c_uint32)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--user', default='loa')
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ['--'] else args.command
    account = pwd.getpwnam(args.user)
    if os.geteuid() != 0 or account.pw_uid == 0 or not command:
        parser.error('A root supervisor, normal target user, and command are required')
    os.initgroups(account.pw_name, account.pw_gid)
    os.setgid(account.pw_gid)
    os.setuid(account.pw_uid)
    # Android may lock NO_SETUID_FIXUP: UID changes alone need not discard caps.
    libc = ctypes.CDLL(None, use_errno=True)
    libc.capset.argtypes = (ctypes.POINTER(Header), ctypes.POINTER(Capability))
    libc.capset.restype = ctypes.c_int
    header = Header(0x20080522, 0)  # Linux capability ABI v3, current process.
    empty = (Capability * 2)()
    if libc.capset(ctypes.byref(header), empty) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    # Ambient capabilities cannot survive removal from permitted/inheritable.
    os.environ.update(HOME=account.pw_dir, USER=account.pw_name,
                      LOGNAME=account.pw_name, SHELL=account.pw_shell, PWD=account.pw_dir)
    os.chdir(account.pw_dir)
    os.execvpe(command[0], command, os.environ)


if __name__ == '__main__':
    main()
