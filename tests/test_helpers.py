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


import tempfile


class AudioRoutingTests(unittest.TestCase):
    def test_qualcomm_mixer_paths_selection_and_extraction(self):
        audio = helper('audio')
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'mixer_paths.xml').write_text('<mixer></mixer>', encoding='utf-8')
            (root / 'mixer_paths_qrdsku1.xml').write_text(
                '<mixer>'
                '<ctl name="SEC_TDM_RX_0 Format" value="S32_LE"/>'
                '<ctl name="SEC_TDM_RX_0 SampleRate" value="KHZ_48"/>'
                '<ctl name="SEC_TDM_RX_0 Channels" value="Four"/>'
                '<path name="deep-buffer-playback">'
                '<ctl name="SEC_TDM_RX_0 Audio Mixer MultiMedia1" value="1"/>'
                '</path>'
                '<path name="speaker">'
                '<ctl name="FSM_Scene" value="0"/>'
                '<ctl name="FSM_Volume" value="255"/>'
                '</path>'
                '</mixer>',
                encoding='utf-8',
            )
            (root / 'sound_trigger_mixer_paths_qrdsku1.xml').write_text('<mixer></mixer>', encoding='utf-8')
            kind, path = audio.select_mixer_xml(root, 'holiqrdsku1sndc', 'holi-qrdsku1-snd-card')
            self.assertEqual(kind, 'qualcomm')
            self.assertEqual(path.name, 'mixer_paths_qrdsku1.xml')
            ctls = dict(audio.extract_qualcomm_speaker_controls(path))
            self.assertEqual(ctls['SEC_TDM_RX_0 Format'], 'S32_LE')
            self.assertEqual(ctls['SEC_TDM_RX_0 Audio Mixer MultiMedia1'], '1')
            self.assertEqual(ctls['FSM_Volume'], '255')
            self.assertEqual(audio.infer_speaker_channels(list(ctls.items())), 4)
            applied = dict(audio.apply_speaker_controls(
                0,
                list(ctls.items()),
                {'SEC_TDM_RX_0 Format', 'SEC_TDM_RX_0 Audio Mixer MultiMedia1', 'FSM_Volume', 'FSM_Module_Switch'},
                dry_run=True,
            ))
            self.assertEqual(applied['FSM_Module_Switch'], 'On')

    def test_unisoc_audio_route_extraction_and_pcm_selection(self):
        audio = helper('audio')
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'audio_route.xml').write_text(
                '<audio_route>'
                '<be_switch>'
                '<smartpa_p device00="0x1,0x2"><on><ctl name="S_NORMAL_AP01_P_HIFI SWITCH" val="1"/></on></smartpa_p>'
                '</be_switch>'
                '<vbc_iis_mux>'
                '<smartpa_p device00="0x1,0x2"><on><ctl name="SYS_IIS1" val="vbc_iism0"/></on></smartpa_p>'
                '</vbc_iis_mux>'
                '<devices>'
                '<speaker device="0x2"><on><ctl name="aw_dev_0_switch" val="1"/></on></speaker>'
                '</devices>'
                '</audio_route>',
                encoding='utf-8',
            )
            kind, path = audio.select_mixer_xml(root, 'sprdphonesc2730', 'sprdphone-sc2730')
            self.assertEqual(kind, 'unisoc')
            ctls = dict(audio.extract_unisoc_speaker_controls(path))
            self.assertEqual(ctls['S_NORMAL_AP01_P_HIFI SWITCH'], '1')
            self.assertEqual(ctls['SYS_IIS1'], 'vbc_iism0')
            self.assertEqual(ctls['aw_dev_0_switch'], '1')
            pcms = audio.parse_asound_pcm('00-00: FE_ST_NORMAL_AP01 (*) : : playback 1 : capture 1\n')
            self.assertEqual(audio.select_playback_pcm(pcms, 0), 'hw:0,0')


class AdvisorTests(unittest.TestCase):
    def test_adreno_tier_a_and_mali_virpipe_tier_b(self):
        advisor = helper('advisor')
        adreno = advisor.analyze_device({
            'serial': 'abc',
            'model': 'SM_X210',
            'device': 'gta9pwifi',
            'rooted': True,
            'arch': 'aarch64',
            'soc_platform': 'holi',
            'hardware': 'qcom',
            'kernel': '5.4.249',
            'display_backend': 'DRM/KMS (/dev/dri/card0)',
            'drm_driver': 'msm_drm',
            'drm_output': 'DSI-1',
            'gpu_vendor': 'Qualcomm Adreno (/dev/kgsl-3d0)',
            'backlight': 'panel0-backlight (max=255)',
            'touch_device': 'chipone-tddi',
            'alsa': 'holiqrdsku1sndc',
            'audio_xml': 'qualcomm',
            'wifi_iface': 'wlan0',
            'iio': 'hal-only',
            'bt': 'hciuart',
            'defex': True,
            'chroots': ['archlinux'],
        })
        self.assertIn('Tier A', adreno['tier'])
        self.assertEqual(adreno['recommended_renderer'], 'vulkan')

        mali = advisor.analyze_device({
            'serial': 'def',
            'model': 'SM_X200',
            'device': 'gta8wifi',
            'rooted': True,
            'arch': 'aarch64',
            'soc_platform': 'ums512',
            'hardware': 'ums512',
            'kernel': '4.14.199',
            'display_backend': 'DRM/KMS (/dev/dri/card0)',
            'drm_driver': 'sprd-drm',
            'drm_output': 'DSI-1',
            'gpu_vendor': 'ARM Mali (/dev/mali0)',
            'mali_ddk': 'r34p0-01eac0',
            'backlight': 'sprd_backlight (max=255)',
            'touch_device': 'himax-touchscreen',
            'alsa': 'sprdphonesc2730',
            'audio_xml': 'unisoc',
            'wifi_iface': 'wlan0',
            'iio': 'sprd-sensorhub',
            'bt': 'hal-only',
            'defex': False,
            'has_ion': True,
            'virgl_installed': True,
            'libmali_installed': False,
            'chroots': ['archlinux'],
        })
        self.assertIn('Tier B', mali['tier'])
        self.assertEqual(mali['recommended_renderer'], 'virpipe')
        report = advisor.format_advisor_report({'model': 'SM_X200', 'device': 'gta8wifi', 'serial': 'def'}, mali)
        self.assertIn('LOA DEVICE COMPATIBILITY ADVISOR', report)
        self.assertIn('Unisoc sprd-sensorhub', report)

    def test_unrooted_device_is_blocked(self):
        advisor = helper('advisor')
        res = advisor.analyze_device({'rooted': False})
        self.assertEqual(res['tier'], 'BLOCKED')


if __name__ == '__main__':
    unittest.main()
