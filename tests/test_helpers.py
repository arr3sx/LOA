"""Regression tests for capability discovery, calibration, and DHCP fallback."""
import contextlib
import importlib.util
import io
import os
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]


def helper(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'helpers' / f'loa-{name}.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


display = helper('display')
udev = helper('udev')
network = helper('network')


class CalibrationTests(unittest.TestCase):
    def test_identity(self):
        points = [(0, 0), (1, 0), (0, 1)]
        self.assertEqual(display.affine(points, points), (1, 0, 0, 0, 1, 0))

    def test_reversed_panel_with_landscape_transform(self):
        # A reversed digitizer observed in a user-selected landscape orientation.
        logical = [(0, 0), (1, 0), (0, 1)]
        expected_native = [display.logical_to_native('90', x, y) for x, y in logical]
        raw = [(1-x, 1-y) for x, y in expected_native]
        matrix = display.orientation_matrix(display.affine(raw, expected_native))
        self.assertEqual(matrix, (-1, 0, 1, 0, -1, 1))

    def test_corner_imprecision_does_not_stretch_the_panel(self):
        matrix = display.orientation_matrix((-1.31, -.03, 1.14, .14, -1.28, 1.05))
        self.assertEqual(matrix, (-1, 0, 1, 0, -1, 1))

    def test_swapped_axes(self):
        matrix = display.orientation_matrix((0, 1.2, -.1, -1.1, 0, 1.02))
        self.assertEqual(matrix, (0, 1, 0, -1, 0, 1))

    def test_collinear_points_are_rejected(self):
        with self.assertRaises(ValueError):
            display.affine([(0, 0), (.5, .5), (1, 1)], [(0, 0), (1, 0), (0, 1)])

    def test_ambiguous_orientation_is_rejected(self):
        with self.assertRaises(ValueError):
            display.orientation_matrix((1, .5, 0, 1, .2, 0))


class InputTests(unittest.TestCase):
    def test_kernel_capability_words_keep_their_zero_padding(self):
        self.assertEqual(udev.capability_bits('10 0', 64), 16 << 64)

    def test_power_button_is_a_keyboard_without_touch_capability(self):
        props = udev.input_properties(1 << 1, 1 << 116, 0, 0)
        self.assertEqual(props['ID_INPUT_KEYBOARD'], '1')
        self.assertNotIn('ID_INPUT_TOUCHSCREEN', props)

    def test_multitouch_is_not_a_keyboard(self):
        props = udev.input_properties((1 << 1) | (1 << 3), 1 << 330, (1 << 53) | (1 << 54), 0)
        self.assertEqual(props['ID_INPUT_TOUCHSCREEN'], '1')
        self.assertNotIn('ID_INPUT_KEYBOARD', props)

    def test_mouse_is_not_a_touchscreen(self):
        props = udev.input_properties(6, 1 << 272, 0, 3)
        self.assertEqual(props['ID_INPUT_MOUSE'], '1')
        self.assertNotIn('ID_INPUT_TOUCHSCREEN', props)


class NetworkTests(unittest.TestCase):
    def test_missing_routes_use_dhcp_and_do_not_replace_routes(self):
        def response(*args):
            text = ''
            if args[:3] == ('nmcli', '-g', 'IP4.ADDRESS'):
                text = '203.0.113.42/24\n'
            elif args[:3] == ('nmcli', '-g', 'DHCP4.OPTION'):
                text = 'foo = bar | routers = 203.0.113.1 | subnet_mask = 255.255.255.0'
            return SimpleNamespace(stdout=text, stderr='', returncode=0)
        with patch.object(network, 'run', side_effect=response) as run, \
             patch('sys.argv', ['network.py', 'wifi9', 'up']), \
             patch.dict(os.environ, {}, clear=True), contextlib.redirect_stdout(io.StringIO()):
            network.main()
        commands = [call.args for call in run.call_args_list]
        self.assertIn(('ip', '-4', 'route', 'add', 'default', 'via', '203.0.113.1',
                       'dev', 'wifi9', 'metric', '42760'), commands)
        self.assertFalse(any('replace' in command for command in commands))

    def test_disconnect_does_not_add_routes(self):
        with patch.object(network, 'run') as run, patch('sys.argv', ['network.py', 'wifi9', 'down']):
            network.main()
            run.assert_not_called()


class OrientationTests(unittest.TestCase):
    def test_gravity_vector_maps_to_steinerd_orientations(self):
        steinerd = helper('steinerd')
        self.assertEqual(steinerd.accel_to_orientation(0.0, 9.8, 0.2), 'normal')
        self.assertEqual(steinerd.accel_to_orientation(0.0, -9.8, 0.2), 'bottom-up')
        self.assertEqual(steinerd.accel_to_orientation(9.8, 0.1, 0.2), 'left-up')
        self.assertEqual(steinerd.accel_to_orientation(-9.8, 0.1, 0.2), 'right-up')
        self.assertEqual(steinerd.accel_to_orientation(0.2, 0.1, 9.8), 'undefined')


if __name__ == '__main__':
    unittest.main()
