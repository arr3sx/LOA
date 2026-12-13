#!/usr/bin/env python3
"""Repair missing DHCP routes using portable iproute2 calls on older kernels."""
import ipaddress
import os
import re
import subprocess
import sys


def run(*args):
    return subprocess.run(args, text=True, capture_output=True, timeout=10)


def main():
    if len(sys.argv) < 3 or sys.argv[2] not in ('up', 'dhcp4-change', 'reapply'):
        return
    iface = sys.argv[1]
    if not re.fullmatch(r'[A-Za-z0-9_.:-]+', iface):
        raise SystemExit('Invalid interface name')
    address = os.environ.get('IP4_ADDRESS_0', '').split()
    if not address:
        address = run('nmcli', '-g', 'IP4.ADDRESS', 'device', 'show', iface).stdout.split()
    routers = os.environ.get('DHCP4_ROUTERS', '').split()
    if not routers:
        options = run('nmcli', '-g', 'DHCP4.OPTION', 'device', 'show', iface).stdout
        routers = next((line.split(' = ', 1)[1].split() for line in options.replace(' | ', '\n').splitlines()
                        if line.startswith('routers = ')), [])
    if not address or not routers:
        return
    network = ipaddress.IPv4Interface(address[0]).network
    router = ipaddress.IPv4Address(routers[0])
    if router not in network:
        return
    routes = run('ip', '-4', 'route', 'show', 'dev', iface).stdout
    if not any(line.split()[0] == str(network) for line in routes.splitlines() if line):
        result = run('ip', '-4', 'route', 'add', str(network), 'dev', iface, 'metric', '42760')
        if result.returncode:
            raise SystemExit(result.stderr)
    if not run('ip', '-4', 'route', 'show', 'default', 'dev', iface).stdout.strip():
        result = run('ip', '-4', 'route', 'add', 'default', 'via', str(router), 'dev', iface,
                     'metric', '42760')
        if result.returncode:
            raise SystemExit(result.stderr)
        print(f'LOA: supplied missing DHCP routes on {iface}')


if __name__ == '__main__':
    main()
