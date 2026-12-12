#!/usr/bin/env python3
"""Bit checks for the Gen2 sequence. No device access."""
import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
LOADER = importlib.machinery.SourceFileLoader('cmp100_gen2', str(ROOT / 'unlock' / 'cmp100-gen2'))
SPEC = importlib.util.spec_from_loader(LOADER.name, LOADER)
gen2 = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(gen2)
WIDTH_LOADER = importlib.machinery.SourceFileLoader('cmp100_width', str(ROOT / 'unlock' / 'cmp100-width'))
WIDTH_SPEC = importlib.util.spec_from_loader(WIDTH_LOADER.name, WIDTH_LOADER)
width = importlib.util.module_from_spec(WIDTH_SPEC)
WIDTH_LOADER.exec_module(width)


class Gen2Bits(unittest.TestCase):
    def test_post_init_snapshot(self):
        self.assertTrue(gen2.snapshot_ok(0, 0xC0B46500, 0x08089000, 0x00010036))
        self.assertFalse(gen2.snapshot_ok(0x81, 0xC0B46500, 0x08089000, 0x00010036))
        self.assertFalse(gen2.snapshot_ok(0, 0xC0B46500, 0x08049000, 0x00010036))
        self.assertFalse(gen2.snapshot_ok(0, 0xC0B46500, 0x08089000, 0x00020032))

    def test_speed_field_keeps_width_bit(self):
        updated = gen2.speed_word(0x08089000)
        self.assertEqual(updated, 0x08049000)
        self.assertEqual(updated & 0xF8000000, 0x08000000)
        with self.assertRaises(ValueError):
            gen2.speed_word(0x00089000)

    def test_retrain_never_sets_link_disable(self):
        for seed in (0x0000, 0x0010, 0x0020, 0x0043, 0xFFFF):
            word = gen2.retrain_word(seed)
            self.assertEqual(word & 0x0010, 0)
            self.assertEqual(word & 0x0020, 0x0020)
        disabled = gen2.link_disable_word(0x0040)
        self.assertEqual(disabled & 0x0010, 0x0010)
        self.assertEqual(gen2.retrain_word(disabled) & 0x0010, 0)
        self.assertEqual(gen2.link_detect_word(disabled) & 0x0010, 0)

    def test_target_speed_is_low_nibble_rmw(self):
        self.assertEqual(gen2.target_word(0x0001), 0x0002)
        self.assertEqual(gen2.target_word(0x0151), 0x0152)
        self.assertEqual(gen2.target_word(0xABC1), 0xABC2)
        self.assertEqual(gen2.target_word(0xABC1) & ~0x000F, 0xABC0)

    def test_width_word_refuses_cleared_keep_bits(self):
        for code in (0, 2, 4, 8):
            with self.assertRaises(ValueError):
                gen2.width_word(0x08009000, code)
            decision, _detail = gen2.ladder_decision(0x08009000, code)
            self.assertEqual(decision, 'refuse')
        updated = gen2.width_word(0x08009000, 16)
        self.assertEqual(updated, 0x80009000)
        self.assertNotEqual(updated & gen2.HIGH_KEEP, 0)
        self.assertEqual(gen2.ladder_decision(0x08009000, 16)[0], 'write')

    def test_non_cmp_is_refused_and_gen2_same_width_is_noop(self):
        self.assertEqual(gen2.classify_gen2('0x10de', '0x15f8', '2.5 GT/s PCIe', '1'), 'refuse')
        self.assertEqual(gen2.classify_gen2('0x1002', '0x15c2', '2.5 GT/s PCIe', '1'), 'refuse')
        self.assertEqual(gen2.classify_gen2('0x10de', '0x15c2', '5.0 GT/s PCIe', '1'), 'noop')
        self.assertEqual(gen2.classify_gen2('0x10de', '0x15c2', '5.0 GT/s PCIe', '16'), 'noop')
        self.assertEqual(gen2.classify_gen2('0x10de', '0x15c2', '2.5 GT/s PCIe', '1'), 'apply')
        self.assertFalse(gen2.leave_link_alone('5.0 GT/s PCIe', ''))

    def test_width_defaults_off_and_port_guard(self):
        self.assertEqual(gen2.width_mode(None), 'off')
        self.assertEqual(gen2.width_mode(''), 'off')
        self.assertEqual(gen2.width_mode('off'), 'off')
        self.assertEqual(gen2.boot_width_action(None), 'off')
        self.assertEqual(gen2.boot_width_action('16 0000:02:00.0'), 'run')
        self.assertFalse(gen2.port_cycle_allowed(True, True, 1))
        self.assertFalse(gen2.port_cycle_allowed(False, False, 2))
        self.assertTrue(gen2.port_cycle_allowed(False, True, 1))
        self.assertTrue(gen2.width_preinit_ok(0x81, 0x08009000, 1))
        self.assertFalse(gen2.width_preinit_ok(0, 0x08089000, 1))
        self.assertFalse(gen2.width_advertised(1, 1))
        self.assertTrue(gen2.width_advertised(1, 16))
        self.assertTrue(gen2.link_returned({'speed': 2, 'width': 1, 'training': 0}))
        self.assertFalse(gen2.link_returned({'speed': 1, 'width': 0, 'training': 0}))
        self.assertFalse(gen2.link_returned({'speed': 0, 'width': 1, 'training': 0}))
        self.assertFalse(gen2.link_returned(None))
        self.assertEqual(width.parse_mode('off'), ('off', None, None))
        self.assertEqual(width.parse_mode(''), ('off', None, None))
        self.assertEqual(width.parse_mode('16 0000:02:00.0'), ('run', 16, ['0000:02:00.0']))
        self.assertEqual(width.parse_mode('16 all'), ('run', 16, 'all'))
        self.assertEqual(width.parse_mode('all'), ('run', 16, 'all'))
        self.assertEqual(width.parse_mode('16'), ('run', 16, 'all'))
        self.assertEqual(
            width.parse_mode('16 0000:01:00.0 0000:03:00.0'),
            ('run', 16, ['0000:01:00.0', '0000:03:00.0']))
        self.assertEqual(width.parse_mode('16 all 0000:02:00.0'), ('bad', None, None))
        self.assertEqual(width.parse_mode('16 0000:02:00.0 0000:02:00.0'), ('bad', None, None))
        self.assertEqual(width.parse_mode('8 0000:02:00.0'), ('bad', None, None))
        self.assertEqual(width.parse_mode('12 0000:02:00.0'), ('off', None, None))
        self.assertEqual(width.parse_mode('12 all'), ('off', None, None))
        present = ['0000:01:00.0', '0000:02:00.0', '0000:03:00.0']
        self.assertIsNone(gen2.patch_selection('off', present))
        self.assertEqual(gen2.patch_selection('16 0000:02:00.0', present), ['0000:02:00.0'])
        self.assertEqual(gen2.patch_selection('16 all', present), present)
        self.assertEqual(gen2.patch_selection('12 0000:02:00.0', present), ['0000:02:00.0'])
        self.assertEqual(gen2.patch_selection('12 all', present), present)
        self.assertEqual(gen2.patch_selection('16 0000:09:00.0', present), [])
        saved = width.gen2.cmp_bdfs
        width.gen2.cmp_bdfs = lambda: ['0000:01:00.0', '0000:02:00.0']
        try:
            self.assertEqual(width.resolve_targets('all'), ['0000:01:00.0', '0000:02:00.0'])
            self.assertEqual(width.resolve_targets(['0000:02:00.0']), ['0000:02:00.0'])
            self.assertIsNone(width.resolve_targets(['0000:03:00.0']))
        finally:
            width.gen2.cmp_bdfs = saved
        self.assertEqual(width.gen2.width_word(0x08009000, 16), gen2.width_word(0x08009000, 16))
        with self.assertRaises(ValueError):
            width.gen2.width_word(0x08009000, 4)

    def test_lost_8c1c0_bits_do_not_retrain(self):
        src = ROOT / 'validation' / 'cmp100_gen2_bar.c'
        with tempfile.TemporaryDirectory(prefix='cmp100-readback-') as work:
            binary = str(pathlib.Path(work) / 'readback')
            build = subprocess.run(
                ['cc', '-DREADBACK_SELFTEST', '-Wall', '-Wextra', '-Werror', '-Wno-unused-function', '-o', binary, str(src)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=60)
            self.assertEqual(build.returncode, 0, build.stderr)

            def check(before, wrote, after):
                return subprocess.run(
                    [binary, '0x8c1c0', hex(before), hex(wrote), hex(after), '1'],
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=10)

            lost = check(0x00010036, 0x00020032, 0x00020000)
            sticky = check(0x00010036, 0x00020032, 0x00020036)
            kept = check(0x00110036, 0x00020032, 0x00120036)
            print(lost.stdout, end='', flush=True)
            print(sticky.stdout, end='', flush=True)
            print(kept.stdout, end='', flush=True)
            self.assertIn('READBACK', lost.stdout)
            self.assertIn('no retrain', lost.stdout)
            self.assertEqual(lost.returncode, 5)
            self.assertFalse(gen2.retrain_allowed(lost.returncode))
            self.assertIn('OK', sticky.stdout)
            self.assertNotIn('READBACK', sticky.stdout)
            self.assertEqual(sticky.returncode, 0)
            self.assertTrue(gen2.retrain_allowed(sticky.returncode))
            self.assertIn('OK', kept.stdout)
            self.assertNotIn('READBACK', kept.stdout)
            self.assertEqual(kept.returncode, 0)
            self.assertTrue(gen2.retrain_allowed(kept.returncode))

    def test_width_zero_stops_before_restore(self):
        status = {'speed': 1, 'width': 0, 'training': 0, 'raw': 0x5001}
        self.assertIsNotNone(width.cycle_stop(status))
        self.assertIsNone(width.cycle_stop({'speed': 2, 'width': 1, 'training': 0}))
        calls = []
        saved = (
            width.setpci_port, width.gen2.wait_port, width.time.sleep,
            width.reapply_memory_and_gen2, width.measured_width, width.restore_files,
        )

        def setpci_port(port, spec):
            calls.append(('setpci', spec))
            return '0000'

        def wait_port(port, seconds=5.0):
            calls.append(('poll', port))
            return status

        def reapply(bdf):
            calls.append(('reapply', bdf))
            return 0

        def measured(bdf, port):
            calls.append(('measure', bdf, port))
            return ('', '', '', '')

        def restore(bdf, override, method):
            calls.append(('restore', bdf))
            return True

        width.setpci_port = setpci_port
        width.gen2.wait_port = wait_port
        width.time.sleep = lambda _seconds: None
        width.reapply_memory_and_gen2 = reapply
        width.measured_width = measured
        width.restore_files = restore
        try:
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                alive = width.cycle_upstream('0000:00:02.0')
                code = width.apply_cycle_result(alive, '0000:02:00.0', '0000:00:02.0', ('hold\n', 'bus\n'))
            text = buf.getvalue()
        finally:
            (
                width.setpci_port, width.gen2.wait_port, width.time.sleep,
                width.reapply_memory_and_gen2, width.measured_width, width.restore_files,
            ) = saved
        print(text, end='', flush=True)
        self.assertFalse(alive)
        self.assertEqual(code, 6)
        self.assertIn('Power the machine off fully (S5). Do not flash.', text)
        self.assertNotIn('12GB_RESTORE', text)
        self.assertNotIn('MEASURE', text)
        kinds = [item[0] for item in calls]
        reapply_calls = kinds.count('reapply')
        print('reapply_memory_and_gen2 calls=%d' % reapply_calls, flush=True)
        self.assertIn('poll', kinds)
        self.assertEqual(reapply_calls, 0)
        self.assertNotIn('measure', kinds)
        self.assertNotIn('restore', kinds)
        self.assertIn('CAP_EXP+30.w=0001', [item[1] for item in calls if item[0] == 'setpci'])
        self.assertIsNotNone(width.cycle_stop({'speed': 1, 'width': 16, 'training': 0, 'raw': 0x0101}))
        self.assertIsNone(width.cycle_stop({'speed': 1, 'width': 16, 'training': 0, 'raw': 0x2101}))

    def test_wide_link_skips_bus_reset(self):
        calls = []
        saved = (
            width.gen2.setpci, width.measured_width, width.restore_files,
            width.reapply_memory_and_gen2, width.finish_wide,
        )

        def setpci(bdf, spec):
            calls.append(('sta', bdf, spec))
            return '2101'

        def measured(bdf, port):
            calls.append(('measure', bdf, port))
            return ('2.5 GT/s PCIe', '16', '2.5 GT/s PCIe', '16')

        def restore(bdf, override, method):
            calls.append(('restore', bdf))
            return True

        def reapply(bdf):
            calls.append(('reapply', bdf))
            return 0

        def finish(bdf):
            calls.append(('finish', bdf))
            return 0

        width.gen2.setpci = setpci
        width.measured_width = measured
        width.restore_files = restore
        width.reapply_memory_and_gen2 = reapply
        width.finish_wide = finish
        try:
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                code = width.apply_cycle_result(True, '0000:02:00.0', '0000:00:02.0', ('hold\n', 'bus\n'))
            text = buf.getvalue()
        finally:
            (
                width.gen2.setpci, width.measured_width, width.restore_files,
                width.reapply_memory_and_gen2, width.finish_wide,
            ) = saved
        print(text, end='', flush=True)
        self.assertEqual(code, 0)
        self.assertIn('WIDTH_PASS measured x16', text)
        self.assertIn('WIDTH_HOLD no bus reset', text)
        self.assertNotIn('12GB_RESTORE', text)
        kinds = [item[0] for item in calls]
        print('reapply_memory_and_gen2 calls=%d' % kinds.count('reapply'), flush=True)
        self.assertEqual(kinds.count('reapply'), 0)
        self.assertNotIn('restore', kinds)
        self.assertEqual(kinds.count('sta'), 2)
        self.assertEqual(kinds.count('finish'), 1)

    def test_helper_source_and_launch_do_not_reset(self):
        data = width.helper_c_bytes((ROOT / 'unlock' / 'cmp100-12gb.sh').read_bytes())
        self.assertEqual(hashlib.sha256(data).hexdigest(), width.HELPER_C_SHA256)
        argv = width.helper_launch('/tmp/gp100_cfg1_race', '0000:02:00.0')
        self.assertEqual(argv[-2:], ['0000:02:00.0', '0x02669000'])
        self.assertNotIn('reset', argv)

    def test_remember_kept_writes_one_bdf(self):
        with tempfile.TemporaryDirectory(prefix='cmp100-kept-') as work:
            path = pathlib.Path(work) / 'kept'
            self.assertTrue(width.remember_kept('0000:02:00.0', path))
            self.assertTrue(width.remember_kept('0000:02:00.0', path))
            self.assertEqual(path.read_text(), '0000:02:00.0\n')
            self.assertEqual(width.kept_bdfs(path.read_text()), ['0000:02:00.0'])

    def test_twelve_gb_boot_skips_kept_file(self):
        text = (ROOT / 'unlock' / 'cmp100-12gb.sh').read_text()
        main = text.split('def main(', 1)[1].split('PY_ENGINE', 1)[0]
        self.assertEqual(main.count('/run/cmp100-width.kept'), 1)
        boot = main.index('if args.boot:')
        skip = main.index("kept_path=pathlib.Path('/run/cmp100-width.kept')")
        apply = main.index("Controller(backend,'apply' if args.apply or args.boot else 'check'")
        self.assertLess(boot, skip)
        self.assertLess(skip, apply)
        self.assertNotIn('/run/cmp100-width.kept', main[:boot])
        self.assertIn('BOOT_SKIP_KEPT', main[boot:apply])
        self.assertIn('BOOT_SKIP_UNSELECTED', main[boot:apply])
        self.assertIn('/etc/cmp100-width.mode', main[boot:apply])

    def test_finish_wide_binds_then_gen2(self):
        calls = []
        saved = (width.subprocess.run, width.subprocess.Popen, width.bind_nvidia, width.remember_kept, width.reread_link)

        def run(cmd, **kwargs):
            calls.append(tuple(cmd))
            class Result:
                returncode = 0
                stdout = 'GEN2_PASS\n'
            return Result()

        def popen(cmd, **kwargs):
            calls.append(tuple(cmd))
            kwargs['stdout'].write('ARMED trigger=0x02559000 target=0x02669000 OPT_FBIO=0x0000000f active=\nHIT_NS=1\n')
            kwargs['stdout'].flush()

            class Proc:
                def poll(self):
                    return 0

                def wait(self, timeout=None):
                    return 0

                def terminate(self):
                    calls.append(('terminate',))

                def kill(self):
                    calls.append(('kill',))
            return Proc()

        def bind(bdf):
            calls.append(('bind', bdf))

        def remember(bdf, path=None):
            calls.append(('kept', bdf))
            return True

        def reread(bdf):
            calls.append(('reread', bdf))
            return 0

        width.subprocess.run = run
        width.subprocess.Popen = popen
        width.bind_nvidia = bind
        width.remember_kept = remember
        width.reread_link = reread
        try:
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                code = width.finish_wide('0000:02:00.0')
            text = buf.getvalue()
        finally:
            width.subprocess.run, width.subprocess.Popen, width.bind_nvidia, width.remember_kept, width.reread_link = saved
        print(text, end='', flush=True)
        self.assertEqual(code, 0)
        self.assertIn('FULL_PATCH no bus reset', text)
        self.assertIn('GEN2_AFTER_WIDTH', text)
        flat = [' '.join(item) if item and item[0] not in ('bind', 'kept') else '' for item in calls]
        self.assertTrue(any('gcc' in item for item in flat))
        self.assertTrue(any(item.endswith('0000:02:00.0 0x02669000') for item in flat))
        self.assertTrue(any('cmp100-gen2 --apply 0000:02:00.0' in item for item in flat))
        self.assertFalse(any('reset' in item for item in flat))
        bind_at = calls.index(('bind', '0000:02:00.0'))
        kept_at = calls.index(('kept', '0000:02:00.0'))
        gen2_at = next(i for i, item in enumerate(calls) if 'cmp100-gen2' in ' '.join(item))
        reread_at = calls.index(('reread', '0000:02:00.0'))
        self.assertLess(bind_at, kept_at)
        self.assertLess(kept_at, gen2_at)
        self.assertLess(gen2_at, reread_at)


if __name__ == '__main__':
    unittest.main()
