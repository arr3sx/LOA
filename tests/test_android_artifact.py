"""Verify the bundled Android helper is intact and rebuilt after source edits."""
import hashlib
import json
from pathlib import Path
import struct
import unittest
import zlib

ROOT = Path(__file__).resolve().parents[1]


class AndroidArtifactTests(unittest.TestCase):
    def test_dex_integrity_and_source_manifest(self):
        source = (ROOT / 'android/NetworkPolicy.java').read_bytes().replace(b'\r\n', b'\n')
        data = (ROOT / 'android/loa-network-policy.dex').read_bytes()
        manifest = json.loads((ROOT / 'android/manifest.json').read_text())
        self.assertTrue(data.startswith(b'dex\n'))
        self.assertEqual(hashlib.sha1(data[32:]).digest(), data[12:32])
        self.assertEqual(zlib.adler32(data[12:]) & 0xffffffff, struct.unpack('<I', data[8:12])[0])
        self.assertEqual(manifest['source_sha256'], hashlib.sha256(source).hexdigest())
        self.assertEqual(manifest['dex_sha256'], hashlib.sha256(data).hexdigest())


if __name__ == '__main__':
    unittest.main()
