#!/usr/bin/env python3
"""Explicit, user-guided display configuration; never selects settings by model."""
import argparse
try:
    import fcntl
except ImportError:
    fcntl = None  # Touch capture executes on Linux; calibration math is portable.
import json
import os
from pathlib import Path
import select
import socket
import struct
import time


def affine(samples, targets):
    (x1, y1), (x2, y2), (x3, y3) = samples
    determinant = x1 * (y2 - y3) + x2 * (y3 - y1) + x3 * (y1 - y2)
    if abs(determinant) < 0.1:
        raise ValueError('Touch points are too close or collinear; repeat calibration.')
    def row(values):
        z1, z2, z3 = values
        return ((z1 * (y2-y3) + z2 * (y3-y1) + z3 * (y1-y2)) / determinant,
                (z1 * (x3-x2) + z2 * (x1-x3) + z3 * (x2-x1)) / determinant,
                (z1 * (x2*y3-x3*y2) + z2 * (x3*y1-x1*y3) + z3 * (x1*y2-x2*y1)) / determinant)
    return row([p[0] for p in targets]) + row([p[1] for p in targets])


def orientation_matrix(matrix):
    """Corner gestures identify axes, not precise physical screen extents."""
    first = matrix[:2]
    second = matrix[3:5]
    x_axis = max(range(2), key=lambda i: abs(first[i]))
    y_axis = max(range(2), key=lambda i: abs(second[i]))
    if x_axis == y_axis:
        raise ValueError('Ambiguous touch axes; repeat the three corner taps.')
    result = []
    for row, axis in ((first,x_axis),(second,y_axis)):
        sign = 1 if row[axis] > 0 else -1
        values = [0,0,1 if sign < 0 else 0]
        values[axis] = sign
        result.extend(values)
    return tuple(result)


def logical_to_native(rotation, x, y):
    return {'normal': (x,y), '90': (y,1-x), '180': (1-x,1-y), '270': (1-y,x)}[rotation]


def control(method, params=None):
    path = Path(os.environ['XDG_RUNTIME_DIR']) / 'denial/control.sock'
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(15)
        connection.connect(str(path))
        connection.sendall((json.dumps({'version': 1, 'id': 1, 'method': method,
                                       'params': params}) + '\n').encode())
        stream = connection.makefile('rb')
        response = json.load(stream)
    if response.get('error'):
        raise ValueError(response['error'])
    return response['result']


def configure_output(output, rotation, scale):
    state = control('outputs.get')
    requested = []
    for current in state['outputs']:
        values = {key: current[key] for key in ('name', 'enabled', 'powered', 'x', 'y',
                  'scale', 'transform', 'adaptive_sync')}
        values['mode'] = {key: current['current_mode'][key]
                          for key in ('width', 'height', 'refresh_millihz')}
        if current['name'] == output:
            values['transform'] = rotation
            if scale is not None:
                values['scale'] = scale
        requested.append(values)
    if not any(v['name'] == output for v in requested):
        raise ValueError('Selected output is not connected')
    return control('outputs.apply', {'serial': state['serial'], 'persistent': True,
                   'primary_output': state.get('primary_output'), 'outputs': requested})


def capture_touch(device, timeout=60):
    size = struct.calcsize('llHHi')
    with open(device, 'rb', buffering=0) as stream:
        ranges = [struct.unpack('iiiiii', fcntl.ioctl(stream, 0x80184540+code, bytes(24)))
                  for code in (53,54)]
        deadline = time.monotonic() + timeout
        point = [(axis[0]-axis[1])/(axis[2]-axis[1]) for axis in ranges]
        released = False
        while time.monotonic() < deadline:
            if not select.select([stream], [], [], min(1, deadline-time.monotonic()))[0]:
                continue
            record = stream.read(size)
            if len(record) != size:
                raise ValueError('Touch device disconnected')
            _,_,kind,code,value = struct.unpack('llHHi',record)
            if kind == 3 and code in (53,54):
                axis=code-53
                point[axis] = (value-ranges[axis][1])/(ranges[axis][2]-ranges[axis][1])
            if kind == 3 and code == 57 and value == -1:
                released = True
            if kind == 0 and released and None not in point:
                return point
        raise TimeoutError('No complete touch received within 60 seconds')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    capture = sub.add_parser('capture')
    capture.add_argument('device')
    output = sub.add_parser('output')
    output.add_argument('name')
    output.add_argument('rotation', choices=['normal','90','180','270'])
    output.add_argument('--scale', type=float)
    save = sub.add_parser('save')
    save.add_argument('path', type=Path)
    save.add_argument('output')
    save.add_argument('rotation', choices=['normal','90','180','270'])
    solve = sub.add_parser('solve')
    solve.add_argument('rotation', choices=['normal','90','180','270'])
    solve.add_argument('samples', help='JSON array of upper-left, upper-right, lower-left raw points')
    args=parser.parse_args()
    if args.command == 'capture':
        print(json.dumps(capture_touch(args.device)))
    elif args.command == 'output':
        print(json.dumps(configure_output(args.name,args.rotation,args.scale)))
    elif args.command == 'save':
        lines=args.path.read_text().splitlines() if args.path.exists() else []
        lines=[line for line in lines if not line.startswith(f'transform={args.output},')]
        lines.append(f'transform={args.output},{args.rotation}')
        args.path.parent.mkdir(parents=True,exist_ok=True)
        args.path.write_text('\n'.join(lines)+'\n')
    else:
        samples=json.loads(args.samples)
        targets=[logical_to_native(args.rotation,x,y) for x,y in ((0,0),(1,0),(0,1))]
        print(' '.join(str(value) for value in orientation_matrix(affine(samples,targets))))


if __name__ == '__main__':
    main()
