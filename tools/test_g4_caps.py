#!/usr/bin/env python3
"""9A78 compiler caps are the G4 shape, not the 8-bank donor.

The oracle is the TGL PRM Vol4 population, independent of the JSON file.
This does not load libigc-tgl or compile a Photos pixel shader.
"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PRM = {"eus": 48, "dss": 3, "native_subslices": 6, "l3_banks": 6, "urb_kib": 384}
caps = json.loads((ROOT / "tools/g4_caps.json").read_text())
policy = json.loads((ROOT / "tools/policy.json").read_text())
assert caps["device_id"] == "9a78"
assert caps["device_id"] in policy["device_ids"]
assert caps["l3_banks"] != caps["donor_l3_banks"]
assert caps["platform_id"] != caps["donor_platform_id"]
for key, value in PRM.items():
    assert caps[key] == value, (key, caps[key], value)
assert caps["urb_kib"] == 64 * caps["l3_banks"]
sources = (ROOT / "docs/SOURCES.md").read_text()
assert "9A78" in sources and "6 L3 banks" in sources
print("PASS Graphics G4 caps are 48 EU / 3 DSS / 6 banks, not the 8-bank donor")
