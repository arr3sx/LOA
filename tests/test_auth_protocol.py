"""Check authentication broker peer identity and request bounds without PAM."""
import importlib.util
from pathlib import Path
import socket
import struct
from types import SimpleNamespace
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('loa_auth', Path(__file__).resolve().parents[1] / 'helpers/loa-auth.py')
auth = importlib.util.module_from_spec(spec)
spec.loader.exec_module(auth)


class Connection:
    def __init__(self, uid, data):
        self.uid, self.data, self.output = uid, data, b''
    def __enter__(self):
        return self
    def __exit__(self, *args):
        pass
    def settimeout(self, timeout):
        pass
    def getsockopt(self, *args):
        return struct.pack('3i', 42, self.uid, self.uid)
    def recv(self, size):
        data, self.data = self.data[:size], self.data[size:]
        return data
    def sendall(self, data):
        self.output += data


@unittest.skipUnless(hasattr(socket, 'SO_PEERCRED'), 'Linux authentication transport')
class ProtocolTests(unittest.TestCase):
    def run_request(self, uid, data, accepted=True):
        connection = Connection(uid, data)
        with patch.object(auth, 'authenticate', return_value=accepted) as verify:
            auth.handle(connection, SimpleNamespace(pw_uid=60000, pw_name='loa'))
        return connection, verify

    def test_another_uid_cannot_attempt_authentication(self):
        connection, verify = self.run_request(60001, b'\x00\x08password')
        verify.assert_not_called()
        self.assertEqual(connection.output, b'')

    def test_oversized_request_does_not_reach_pam(self):
        connection, verify = self.run_request(60000, struct.pack('!H', auth.LIMIT + 1))
        verify.assert_not_called()
        self.assertEqual(connection.output, b'')

    def test_embedded_nul_is_rejected(self):
        _, verify = self.run_request(60000, b'\x00\x03a\x00b')
        verify.assert_not_called()

    def test_valid_request_uses_only_the_configured_account(self):
        connection, verify = self.run_request(60000, b'\x00\x08password')
        verify.assert_called_once_with('loa', b'password')
        self.assertEqual(connection.output, b'1')

    def test_failed_pam_authentication_is_not_accepted(self):
        connection, _ = self.run_request(60000, b'\x00\x08password', False)
        self.assertEqual(connection.output, b'0')


if __name__ == '__main__':
    unittest.main()
