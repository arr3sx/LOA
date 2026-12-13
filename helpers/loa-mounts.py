#!/usr/bin/env python3
"""Enable standard setuid programs on the private guest root bind mount only."""
import ctypes
import errno
import os
from pathlib import Path


def main():
    if os.geteuid() != 0 or not Path('/etc/os-release').is_file() or Path('/system/bin/init').exists():
        raise SystemExit('Run mount preparation as root inside the Linux chroot')
    current = os.statvfs('/').f_flag
    if not current & os.ST_NOSUID:
        return
    # statvfs ST_RELATIME and mount MS_RELATIME have different numeric values.
    preserve = 0
    for name, flag in (('ST_RDONLY', 1), ('ST_NODEV', 4), ('ST_NOEXEC', 8),
                       ('ST_SYNCHRONOUS', 16), ('ST_MANDLOCK', 64),
                       ('ST_NOATIME', 1024), ('ST_NODIRATIME', 2048),
                       ('ST_RELATIME', 1 << 21)):
        if current & getattr(os, name, 0):
            preserve |= flag
    libc = ctypes.CDLL(None, use_errno=True)
    libc.mount.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p,
                           ctypes.c_ulong, ctypes.c_void_p)
    libc.mount.restype = ctypes.c_int
    # MS_BIND|MS_REMOUNT changes this mount's flags, never the /data superblock.
    if libc.mount(None, b'/', None, preserve | 4096 | 32, None) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    if os.statvfs('/').f_flag & os.ST_NOSUID:
        raise OSError(errno.EPERM, 'Guest root still has nosuid set')
    print('LOA: enabled password-authenticated setuid tools on the private guest root')


if __name__ == '__main__':
    main()
