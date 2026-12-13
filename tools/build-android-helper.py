#!/usr/bin/env python3
"""Rebuild the bundled Android policy helper with a JDK and Android build tools."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-tools', type=Path, help='Android SDK build-tools version directory')
    args = parser.parse_args()
    tools = args.build_tools
    if tools is None:
        sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
        if not sdk:
            parser.error('Set ANDROID_HOME or pass --build-tools.')
        versions = list((Path(sdk) / 'build-tools').glob('*'))
        tools = max(versions, key=lambda p: tuple(map(int, re.findall(r'\d+', p.name))))
    d8 = tools / ('d8.bat' if os.name == 'nt' else 'd8')
    source = ROOT / 'android/NetworkPolicy.java'
    target = ROOT / 'android/loa-network-policy.dex'
    with tempfile.TemporaryDirectory(prefix='loa-android-build-') as directory:
        subprocess.run(['javac', '--release', '8', '-d', directory, str(source)], check=True)
        subprocess.run([str(d8), '--min-api', '26', '--output', directory,
                        str(Path(directory) / 'org/loa/NetworkPolicy.class')], check=True)
        shutil.copyfile(Path(directory) / 'classes.dex', target)
    source_bytes = source.read_bytes().replace(b'\r\n', b'\n')
    metadata = {'min_api': 26, 'source_sha256': hashlib.sha256(source_bytes).hexdigest(),
                'dex_sha256': hashlib.sha256(target.read_bytes()).hexdigest()}
    (ROOT / 'android/manifest.json').write_text(json.dumps(metadata, indent=2) + '\n')
    print(f'Built {target.name} ({target.stat().st_size} bytes)')


if __name__ == '__main__':
    main()
