#!/usr/bin/env python3
"""Byte-verified MTL compute patches for AppleIntelTGLGraphicsMTLDriver.

Ports rodgod-rr's G15 patches (WhateverXe #331 / #239) into a fail-closed
local tool. The upstream scripts re-sign ad hoc, which is NOT acceptable
on this machine (AMFIAnchor enforces library validation; signing must use
the XePlus Software Signing chain). This tool therefore only patches
bytes: sign the result yourself with the XePlus chain, preserving the
identifier com.apple.driver.AppleIntelTGLGraphicsMTLDriver, e.g.:

    KC="/Users/tsu/.xeplus-ca/xeplus.keychain-db"
    security unlock-keychain -p xeplus "$KC"
    codesign --force --sign "XePlus Software Signing" --keychain "$KC" \
        --identifier com.apple.driver.AppleIntelTGLGraphicsMTLDriver \
        --timestamp=none <patched-binary>

Patches (file offsets in the Tahoe 0.4.6 MTL driver; each is verified
against its exact original bytes before writing, anything else aborts
with no writes):
  btprefetch  0x39048   binding-table prefetch count 31 -> 0 in PatchIDData
  sba3d       0x378a5/0x3795f/0x38e26/0x38e28
                        Wa_1607854226: SBA programmed in 3D mode, then
                        PIPELINE_SELECT back to GPGPU (52-byte block)
  sbainval    0x38e36   PIPE_CONTROL after SBA imm32s gain HDC flush +
                        state/constant/texture/instruction invalidate
                        (requires sba3d applied first)
  sbasempre   0x38c8c   je -> nop6: compute preamble (with SBA) on every
                        dispatch instead of only on heap-change packets
  wino16      0x597fc   fused Winograd fp16 variants -> not-supported exit
                        (fp32 fused kernel kept; wrong fp16 results avoided)

Usage:
  patch_mtl_compute.py estado <binary>
  patch_mtl_compute.py apply  <binary>
  patch_mtl_compute.py remove <binary>
"""
import shutil
import sys
from pathlib import Path


def hx(s):
    return bytes.fromhex(s)


# (name, offset, original, patched) in application order. sbainval's
# original bytes only exist after sba3d, so apply runs in list order and
# remove in reverse order, verifying the expected state at each step.
PATCHES = [
    ("btprefetch", 0x39048 + 2,
     hx("1f00ffffffff0000"), hx("0000ffffffff0000")),
    ("sba3d-byte1", 0x378A5, hx("02"), hx("10")),
    ("sba3d-byte2", 0x3795F, hx("02"), hx("10")),
    ("sba3d-je", 0x38E26, hx("7470"), hx("9090")),
    ("sba3d-block", 0x38E28,
     hx("498b8424c8000000488b48488b1566292500895108488b1554292500"
        "488911b90c00000048014848498b8424c8000000488b5048"),
     hx("498b8424c8000000488b484848ba0400007aa010100048891131d248"
        "89510848895110c7411802130469488340481ce93c000000")),
    ("sbainval", 0x38E34 + 2,
     hx("0400007aa0101000"), hx("0402007aac1c1000")),
    ("sbasempre", 0x38C8C, hx("0f8415020000"), hx("660f1f440000")),
    ("wino16", 0x597FC, hx("02ffffff33ffffff"), hx("cafeffffcafeffff")),
]


def applied_variants(entry):
    """All byte patterns that count as this patch applied.

    sbainval rewrites bytes inside the sba3d block (the movabs immediate
    at block+14), so the block has two applied forms, exactly as upstream
    macos-mtl-sba3d.sh recognizes both.
    """
    name, off, orig, new = entry
    variants = [new]
    if name == "sba3d-block":
        sbainval_new = next(e[3] for e in PATCHES if e[0] == "sbainval")
        delta = 0x38E36 - off
        variants.append(new[:delta] + sbainval_new + new[delta + len(sbainval_new):])
    return variants


def state(entry, data):
    name, off, orig, new = entry
    chunk = data[off:off + len(orig)]
    if chunk == orig:
        return "original"
    if chunk in applied_variants(entry):
        return "applied"
    return "unknown"


def estado(path):
    data = Path(path).read_bytes()
    states = {entry[0]: state(entry, data) for entry in PATCHES}
    for name, st in states.items():
        print(f"{name}: {st}")
    # sba3d sub-patches must agree; report the group as one line too.
    group = {states[k] for k in states if k.startswith("sba3d")}
    print(f"sba3d(group): {group.pop() if len(group) == 1 else 'mixed/unknown'}")
    return states


def transform(path, direction):
    data = bytearray(Path(path).read_bytes())
    order = PATCHES if direction == "apply" else list(reversed(PATCHES))
    for name, off, orig, new in order:
        want, other = (orig, new) if direction == "apply" else (new, orig)
        chunk = bytes(data[off:off + len(want)])
        if chunk == other or (direction == "apply" and chunk in applied_variants((name, off, orig, new))):
            print(f"{name}: already in {direction} state, skipping")
            continue
        if chunk != want:
            print(f"{name}: UNKNOWN bytes at {off:#x} ({chunk.hex()}), aborting, no writes",
                  file=sys.stderr)
            return 1
        data[off:off + len(want)] = other
        print(f"{name}: patched at {off:#x}")
    tmp = Path(str(path) + ".tmp-patch")
    tmp.write_bytes(bytes(data))
    shutil.copystat(path, tmp)
    tmp.replace(path)
    print(f"{direction} complete: {path}")
    return 0


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("estado", "apply", "remove"):
        print(__doc__)
        return 2
    mode, path = sys.argv[1], sys.argv[2]
    if mode == "estado":
        estado(path)
        return 0
    return transform(path, mode)


if __name__ == "__main__":
    sys.exit(main())
