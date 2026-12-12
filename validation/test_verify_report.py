#!/usr/bin/env python3
"""Parser checks for cmp100-verify. No GPU and no lspci."""
import importlib.machinery
import importlib.util
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
LOADER = importlib.machinery.SourceFileLoader('cmp100_verify', str(ROOT / 'unlock' / 'cmp100-verify'))
SPEC = importlib.util.spec_from_loader(LOADER.name, LOADER)
verify = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(verify)

SAMPLE = """
LnkCap:\tPort #0, Speed 2.5GT/s, Width x1, ASPM L0s L1, Exit Latency L0s <512ns, L1 <4us
LnkSta:\tSpeed 2.5GT/s (ok), Width x1 (ok)
UESta:\tDLP- SDES- TLP- FCP- CmpltTO- CmpltAbrt- UnxCmplt- RxOF- MalfTLP- ECRC- UnsupReq- ACSViol-
CESta:\tRxErr- BadTLP- BadDLLP- Rollover- Timeout- AdvNonFatalErr-
Kernel driver in use: nvidia
"""

GEN2 = """
LnkCap:\tPort #0, Speed 5GT/s, Width x1, ASPM L0s
LnkSta:\tSpeed 5GT/s (ok), Width x1 (ok)
UESta:\tDLP- TLP+
CESta:\tRxErr-
"""


class VerifyParse(unittest.TestCase):
    def test_current_link_is_gen1_x1(self):
        link = verify.parse_link(SAMPLE)
        self.assertEqual(link['speed'], '2.5')
        self.assertEqual(link['width'], 'x1')
        self.assertEqual(link['speed_flag'], 'ok')
        self.assertEqual(link['cap_width'], 'x1')
        self.assertEqual(link['uesta'], [])
        self.assertEqual(link['cesta'], [])
        self.assertEqual(link['driver'], 'nvidia')
        self.assertEqual(verify.gen2_status(link['speed']), 'FAIL')
        self.assertEqual(verify.width_status(link['width']), 'x1 (measured)')
        self.assertEqual(verify.capacity_status(12288), 'PASS')
        self.assertEqual(verify.capacity_status(6144), 'FAIL')
        self.assertEqual(verify.capacity_status(None), 'not measured')

    def test_upstream_slot_can_be_wider_than_trained_link(self):
        link = verify.parse_link(
            'LnkCap:\tPort #0, Speed 8GT/s, Width x16, ASPM L1\n'
            'LnkSta:\tSpeed 2.5GT/s (downgraded), Width x1 (downgraded)\n'
        )
        self.assertEqual(link['cap_speed'], '8')
        self.assertEqual(link['cap_width'], 'x16')
        self.assertEqual(link['width_flag'], 'downgraded')
        self.assertEqual(verify.gen2_status(link['speed']), 'FAIL')

    def test_gen2_and_aer_flag(self):
        link = verify.parse_link(GEN2)
        self.assertEqual(verify.gen2_status(link['speed']), 'PASS')
        self.assertEqual(link['uesta'], ['TLP'])
        self.assertEqual(verify.gen2_status(None), 'not measured')
        self.assertEqual(verify.width_status(None), 'not measured')

    def test_probe_lines_and_bdf_normalize(self):
        fields = verify.parse_probe(
            'BDF=0000:02:00.0\n'
            'BW_H2D_MIB_S=201.5 BW_D2H_MIB_S=188.0 BW_MIB=64 BW_CHECK=PASS\n'
            'RESULT=PASS_QUICK FAILURES=0 TESTED_MIB=11264\n'
        )
        self.assertEqual(fields['BDF'], '0000:02:00.0')
        self.assertEqual(fields['RESULT'], 'PASS_QUICK')
        self.assertEqual(fields['BW_D2H_MIB_S'], '188.0')
        self.assertEqual(verify.normalize_bdf('00000000:0A:00.0'), '0000:0a:00.0')


if __name__ == '__main__':
    unittest.main()
