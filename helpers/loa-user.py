#!/usr/bin/env python3
"""Create a Linux account outside Android's system and application UID ranges."""
import grp
import os
from pathlib import Path
import pwd
import subprocess
import tempfile


def atomic_text(path, text):
    mode=path.stat().st_mode & 0o777
    fd, temporary=tempfile.mkstemp(prefix='.loa-',dir=path.parent)
    try:
        with os.fdopen(fd,'w') as stream:
            stream.write(text)
        os.chmod(temporary,mode)
        os.replace(temporary,path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def main():
    if os.geteuid() != 0:
        raise SystemExit('Account setup requires root')
    try:
        account=pwd.getpwnam('loa')
        if 60000 <= account.pw_uid < 65000:
            return
    except KeyError:
        account=None
    used={entry.pw_uid for entry in pwd.getpwall()} | {entry.gr_gid for entry in grp.getgrall()}
    for status in Path('/proc').glob('[0-9]*/status'):
        try:
            for line in status.read_text().splitlines():
                if line.startswith('Uid:'):
                    used.update(map(int,line.split()[1:]))
        except OSError:
            pass
    uid=next((value for value in range(60000,65000) if value not in used),None)
    if uid is None:
        raise SystemExit('No unused Linux UID available')
    if account is None:
        subprocess.run(['groupadd','-g',str(uid),'loa'],check=True)
        subprocess.run(['useradd','-m','-u',str(uid),'-g','loa','-s','/bin/bash','loa'],check=True)
        return
    root=os.stat('/')
    for process in Path('/proc').glob('[0-9]*'):
        try:
            target=(process/'root').stat()
            status=(process/'status').read_text()
            if (target.st_dev,target.st_ino)==(root.st_dev,root.st_ino):
                owner=next(line for line in status.splitlines() if line.startswith('Uid:'))
                if int(owner.split()[1])==account.pw_uid:
                    raise SystemExit('Exit the current Linux session before changing its account UID')
        except (OSError,StopIteration):
            continue
    passwd=Path('/etc/passwd')
    lines=passwd.read_text().splitlines()
    for i,line in enumerate(lines):
        values=line.split(':')
        if values[0]=='loa':
            values[2]=values[3]=str(uid)
            lines[i]=':'.join(values)
    group=Path('/etc/group')
    groups=group.read_text().splitlines()
    for i,line in enumerate(groups):
        values=line.split(':')
        if values[0]=='loa':
            values[2]=str(uid)
            groups[i]=':'.join(values)
    atomic_text(group,'\n'.join(groups)+'\n')
    atomic_text(passwd,'\n'.join(lines)+'\n')
    home=Path(account.pw_dir)
    for parent,directories,files in os.walk(home,followlinks=False):
        for item in [Path(parent)]+[Path(parent)/name for name in directories+files]:
            stat=item.lstat()
            os.lchown(item,uid if stat.st_uid==account.pw_uid else -1,
                      uid if stat.st_gid==account.pw_gid else -1)
    print(f'Linux user loa now uses UID/GID {uid}')


if __name__=='__main__':
    main()
