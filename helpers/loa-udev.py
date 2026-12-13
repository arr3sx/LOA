#!/usr/bin/env python3
"""Supply missing udev metadata from kernel capabilities without input policy."""
import argparse
import os
from pathlib import Path


def capability_bits(value, word_bits=None):
    word_bits = word_bits or os.sysconf('SC_LONG_BIT')
    result = 0
    for word in value.split():
        result = (result << word_bits) | int(word, 16)
    return result


def input_properties(ev, keys, absolute, relative):
    props = {'ID_INPUT': '1'}
    if ev & (1 << 1) and keys:
        props['ID_INPUT_KEY'] = '1'
        # Power and volume-only devices must reach the compositor's keyboard path.
        if keys & ((1 << 116) | (1 << 114) | (1 << 115)) or keys & ((1 << 30) - 1):
            props['ID_INPUT_KEYBOARD'] = '1'
    if absolute & (1 << 53) and absolute & (1 << 54):
        if keys & (1 << 325):
            props['ID_INPUT_TOUCHPAD'] = '1'
        else:
            props['ID_INPUT_TOUCHSCREEN'] = '1'
    elif keys & (1 << 330) and absolute & 3 == 3:
        props['ID_INPUT_TOUCHSCREEN'] = '1'
    if relative & 3 == 3 and keys & (1 << 272):
        props['ID_INPUT_MOUSE'] = '1'
    return props


def read(path, default=''):
    try:
        return path.read_text().strip()
    except OSError:
        return default


def update(path, properties, tags=()):
    existing = read(path).splitlines()
    values = {line[2:].split('=', 1)[0] for line in existing if line.startswith('E:')}
    for key, value in properties.items():
        if key == 'LIBINPUT_CALIBRATION_MATRIX':
            existing = [line for line in existing if not line.startswith('E:LIBINPUT_CALIBRATION_MATRIX=')]
            existing.append(f'E:{key}={value}')
        elif key not in values:
            existing.append(f'E:{key}={value}')
    for tag in tags:
        for prefix in ('G', 'Q'):
            line = f'{prefix}:{tag}'
            if line not in existing:
                existing.append(line)
    path.write_text('\n'.join(existing) + '\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--touch-name', default='')
    parser.add_argument('--calibration', default='')
    args = parser.parse_args()
    data = Path('/run/udev/data')
    data.mkdir(parents=True, exist_ok=True)
    for dev in Path('/sys/class/drm').glob('card[0-9]*'):
        number = read(dev / 'dev')
        if number and '-' not in dev.name:
            update(data / f'c{number}', {'ID_SEAT': 'seat0', 'SUBSYSTEM': 'drm',
                   'DEVNAME': f'/dev/dri/{dev.name}', 'DEVTYPE': 'drm_minor'}, ('seat', 'uaccess'))
    for dev in Path('/sys/class/input').glob('event*'):
        number = read(dev / 'dev')
        if not number:
            continue
        caps = dev / 'device/capabilities'
        props = input_properties(*(capability_bits(read(caps / name, '0'))
                                   for name in ('ev', 'key', 'abs', 'rel')))
        props.update(ID_SEAT='seat0', SUBSYSTEM='input', DEVNAME=f'/dev/input/{dev.name}')
        if args.calibration and read(dev / 'device/name') == args.touch_name:
            props['LIBINPUT_CALIBRATION_MATRIX'] = args.calibration
        update(data / f'c{number}', props, ('seat',))
    for dev in Path('/sys/class/backlight').glob('*'):
        update(data / f'+backlight:{dev.name}', {'SUBSYSTEM': 'backlight', 'ID_SEAT': 'seat0'},
               ('seat', 'uaccess'))
    for dev in Path('/sys/class/net').glob('*'):
        index = read(dev / 'ifindex')
        if index and dev.name != 'lo':
            update(data / f'n{index}', {'SUBSYSTEM': 'net', 'INTERFACE': dev.name})
    for dev in Path('/sys/class/sound').glob('controlC*'):
        number = read(dev / 'dev')
        if number:
            update(data / f'c{number}', {'SUBSYSTEM': 'sound', 'ID_SEAT': 'seat0',
                   'DEVNAME': f'/dev/snd/{dev.name}', 'SOUND_INITIALIZED': '1'}, ('seat', 'uaccess'))
    for dev in Path('/sys/class/power_supply').glob('*'):
        update(data / f'+power_supply:{dev.name}', {'SUBSYSTEM': 'power_supply'})


if __name__ == '__main__':
    main()
