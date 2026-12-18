#!/usr/bin/env python3
"""Static contract checks for the Tahoe VP9 VA adapter payload."""
import hashlib
import json
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class Vp9AdapterTests(unittest.TestCase):
    def setUp(self):
        self.provenance = json.loads((ROOT / 'docs/payload-provenance.json').read_text())
        self.adapter = self.provenance['tahoe_vp9_adapter']

    def test_signed_payload_and_donor_provenance(self):
        for path_key, hash_key in (
            ('source_file', 'source_sha256'),
            ('signed_file', 'signed_sha256'),
            ('donor_file', 'donor_sha256'),
            ('donor_tglva_file', 'donor_tglva_sha256'),
            ('donor_p_file', 'donor_p_sha256'),
        ):
            path = ROOT / self.adapter[path_key]
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), self.adapter[hash_key], str(path))

    def test_source_contract_tokens(self):
        source = (ROOT / self.adapter['source_file']).read_bytes()
        for token in (
            b'appleGvaTested',
            b'__xe_donor',
            b'__xe_tglva',
            b'__xe_p',
            b'xeDyldImageCount',
            b'xeDladdr',
            b'xeTlvBootstrap',
            b'__tlv_bootstrap',
            b'/System/Library/Extensions/AppleIntelICLGraphicsVADriver.bundle/Contents/MacOS/AppleIntelICLGraphicsVADriver',
            b'0x792250',
            b'0x78a0c0',
            b'0x73800004',
            b'0x73810002',
            b'0x738a0001',
        ):
            self.assertIn(token, source, token)
        self.assertNotIn(b'/Users/', source)
        self.assertNotIn(b'/home/', source)

    def test_other_os_payloads_unchanged(self):
        donor = self.adapter['donor_sha256']
        for os_name in ('Big Sur', 'Monterey', 'Ventura', 'Sonoma', 'Sequoia'):
            path = ROOT / f'payloads/{os_name}/Library/GPUBundles/AppleIntelTGLGraphicsVADriver.bundle/Contents/MacOS/AppleIntelTGLGraphicsVADriver'
            self.assertNotEqual(hashlib.sha256(path.read_bytes()).hexdigest(), self.adapter['signed_sha256'], os_name)
        self.assertEqual(hashlib.sha256((ROOT / self.adapter['donor_file']).read_bytes()).hexdigest(), donor)


if __name__ == '__main__':
    unittest.main()
