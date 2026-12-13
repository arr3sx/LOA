"""Regression checks for host deployment failures; no device is required."""
import contextlib
import io
import shlex
import unittest
from unittest.mock import patch

import loa


class DeploymentTests(unittest.TestCase):
    def test_root_command_preserves_quotes(self):
        command = "printf '%s' 'a b'"
        with patch.object(loa, 'run_adb', side_effect=[(0, '0', ''), (0, 'ok', '')]) as adb:
            self.assertEqual(loa.adb_root_shell('serial', command), (True, 'ok'))
        self.assertEqual(shlex.split(adb.call_args.args[0][1]), ['su', '-G', '3003', '-G', '3004', '0', '-c', command])

    def test_failed_command_is_not_retried(self):
        with patch.object(loa, 'run_adb', side_effect=[(0, '0', ''), (1, '', 'failure')]) as adb:
            self.assertEqual(loa.adb_root_shell('serial', 'installer'), (False, 'failure'))
        self.assertEqual(adb.call_count, 2)

    def test_push_preserves_remote_configuration(self):
        with patch.object(loa, 'adb_root_shell', return_value=(True, '')) as root, \
             patch.object(loa, 'run_adb', return_value=(0, '', '')) as adb:
            self.assertTrue(loa.push_scripts('serial'))
        commands = [call.args[1] for call in root.call_args_list]
        self.assertFalse(any('rm -rf' in command for command in commands))
        sources = [call.args[0][1] for call in adb.call_args_list]
        self.assertTrue(any(loa.Path(src).name == 'setup-arch-denial.sh' and loa.Path(src).parent.name == 'installers' for src in sources))

    def test_push_stops_on_directory_failure(self):
        with patch.object(loa, 'adb_root_shell', return_value=(False, 'denied')), \
             patch.object(loa, 'run_adb') as adb:
            self.assertFalse(loa.push_scripts('serial'))
            adb.assert_not_called()

    def test_provisioning_failure_is_reported(self):
        with patch.object(loa.Path, 'is_file', return_value=True), \
             patch.object(loa.subprocess, 'call', return_value=0), \
             patch.object(loa, 'push_scripts', return_value=True), \
             patch.object(loa, 'adb_root_shell', return_value=(False, 'package error')):
            self.assertFalse(loa.install_denial_env('serial', provision_only=True))

    def test_non_arch_install_does_not_deploy(self):
        with patch.object(loa.subprocess, 'call') as deploy:
            self.assertFalse(loa.install_denial_env('serial', 'debian', 'trixie'))
            deploy.assert_not_called()

    def test_install_failure_prevents_launch(self):
        device = {'serial': 'serial', 'state': 'device'}
        with patch('sys.argv', ['loa.py', '--install', '--launch', '--password-stdin']), \
             patch.object(loa.shutil, 'which', return_value='/usr/bin/adb'), \
             patch.object(loa, 'list_devices', return_value=[device]), \
             patch.object(loa, 'probe_device', return_value={'rooted': True, 'arch': 'aarch64'}), \
             patch('sys.stdin', io.StringIO('test-password\n')), \
             patch.object(loa, 'print_report'), \
             patch.object(loa, 'install_denial_env', return_value=False), \
             patch.object(loa, 'launch_loa') as launch:
            self.assertEqual(loa.main(), 1)
            launch.assert_not_called()

    def test_multiple_devices_require_selection(self):
        with patch('sys.argv', ['loa.py', '--push']), \
             patch.object(loa.shutil, 'which', return_value='/usr/bin/adb'), \
             patch.object(loa, 'list_devices', return_value=[
                 {'serial': 'a', 'state': 'device'}, {'serial': 'b', 'state': 'device'}]), \
             contextlib.redirect_stderr(io.StringIO()), \
             self.assertRaises(SystemExit) as result:
            loa.main()
        self.assertEqual(result.exception.code, 2)


if __name__ == '__main__':
    unittest.main()
