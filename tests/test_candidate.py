"""Candidate package integrity and archive path regression tests."""
import hashlib
import io
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import loa


class CandidateTests(unittest.TestCase):
    def bundle(self, directory, corrupt=False):
        packages = {
            'denial-1.2.3-1-aarch64.pkg.tar.zst': b'compositor',
            'denial-flutter-engine-1:1.2.3-1-aarch64.pkg.tar.zst': b'engine',
        }
        sums = '\n'.join(f'{hashlib.sha256(data).hexdigest()}  {name}'
                         for name, data in packages.items()).encode()
        if corrupt:
            packages['denial-1.2.3-1-aarch64.pkg.tar.zst'] = b'tampered'
        path = Path(directory) / 'candidate.tar'
        with tarfile.open(path, 'w') as archive:
            for name, data in {**packages, 'SHA256SUMS': sums}.items():
                info = tarfile.TarInfo('./packages/' + name)
                info.size = len(data)
                archive.addfile(info, io.BytesIO(data))
            data = b'untrusted file'
            info = tarfile.TarInfo('../../outside.txt')
            info.size = len(data)
            archive.addfile(info, io.BytesIO(data))
        return path

    def test_only_verified_packages_are_staged_with_portable_filenames(self):
        with tempfile.TemporaryDirectory() as directory, \
             patch.object(loa, 'adb_root_shell', return_value=(True, '')), \
             patch.object(loa, 'run_adb', return_value=(0, '', '')) as adb:
            self.assertTrue(loa.stage_denial_bundle('serial', self.bundle(directory)))
        self.assertEqual(adb.call_count, 2)
        for call in adb.call_args_list:
            source = call.args[0][1]
            self.assertNotIn(':', Path(source).name)
            self.assertNotIn('outside', source)

    def test_checksum_failure_prevents_any_device_write(self):
        with tempfile.TemporaryDirectory() as directory, \
             patch.object(loa, 'adb_root_shell') as root, \
             patch.object(loa, 'run_adb') as adb:
            self.assertFalse(loa.stage_denial_bundle('serial', self.bundle(directory, corrupt=True)))
            root.assert_not_called()
            adb.assert_not_called()


if __name__ == '__main__':
    unittest.main()
