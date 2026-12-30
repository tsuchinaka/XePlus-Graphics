> [!WARNING]
> **Deprecated:** This repository is deprecated and no longer maintained. Please support the **XeGfx** repository instead: https://github.com/rodgod-rr/XeGfx-intel-drivers

![XePlus Graphics](docs/banner.png)

# XePlus-Graphics

[![Donate with Airtm](https://img.shields.io/badge/Donate-Airtm-0A66FF?style=for-the-badge)](https://airtm.me/tsuchinaka)

Companion graphics repo for [XePlus](https://github.com/tsuchinaka/XePlus) (`v0.0.6`), forked from [WhateverXe-Graphics](https://github.com/b00t0x/WhateverXe-Graphics) (`v0.4.6` base, released as **XePlus-Graphics `0.0.6`**). Installs under `/Library` and rebuilds AuxKC without touching the System volume or snapshots.

> **AI assistance:** AI wrote a lot of this. The diff was reviewed and the result was checked on real hardware before it was committed. If that ruins your day, the door is right there.

> Fork additions have only been tested on an **HP 240 G8** (Core i3-1115G4, UHD G4 `8086:9A78` rev `0x01`, macOS 15.8.3 Sequoia and macOS 26.7.3 Tahoe). Checked-in signed payloads from upstream `v0.4.6` are untouched except the Tahoe MTL and VA bundles (see Status below). If you are on different hardware, use upstream [b00t0x/WhateverXe-Graphics](https://github.com/b00t0x/WhateverXe-Graphics).

[CHANGELOG](CHANGELOG.md) · [Sources & signing](docs/SOURCES.md)

## Status (2026-12-18)

- **Metal shim source updates (extras only, payloads unchanged from 0.0.2):** `extras/mtl-compat/wxeg4_mtl_compat.m` replaces the upstream per-call `dladdr` descriptor wrappers with `__TEXT`-range fast paths for render pass, render pipeline and color attachment descriptors, caches IOSurface-backed `MTLTexture` wrappers per process, caches the IOSurface texture-logging process check, splits slow-PSO diagnostics into gate `wait=` and submission `work=` times, and defers synchronous render-PSO creation behind a non-blocking pending object that compiles through Metal's async entry point on a bounded queue (`WXEG4_PSO_ASYNC=0` disables). Added `extras/mtl-compat/bench_mtl_compile.m` for repeatable cold/warm library and PSO compile, cache-hit and parallel-compile measurements.
- **Tahoe VP9 hardware decode:** the signed Tahoe VA bundle adapter keeps the original Tiger Lake VA driver for H.264/HEVC and routes VP9 sessions to Tahoe's system Ice Lake VA driver, converting Gen11 HCP command batches to Gen12 and appending the VP9 template entry to the accelerator description. The donor driver, `TGLVA` and `P` are embedded in `__TEXT` sections and mapped by the adapter, so sandboxed `WebKit.GPU` clients do not need to `mmap` donor files under `/Library/GPUBundles`. VideoToolbox reports `VTIsHardwareDecodeSupported(VP9) = true` after `VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)`. Source and signing notes are in [`extras/va-compat/`](extras/va-compat/README.md).
- **Tahoe MTL compute patches (#331, provenance stage `mtlcompute`):** binding-table prefetch count 0, `STATE_BASE_ADDRESS` programmed in 3D mode with state/constant/texture/instruction cache invalidate after SBA, SBA emitted on every compute dispatch, fused Winograd fp16 variants excluded. Applied byte-verified by [`extras/mtl-compat/patch_mtl_compute.py`](extras/mtl-compat/patch_mtl_compute.py) and re-signed with the XePlus Software Signing chain (never ad-hoc inside GPUBundles); live-validated on the HP 240 G8 (compat checks 11/11, parallel-compute storm clean with `recoveryCount=0`). All other OS payloads remain byte-identical to the upstream `counter` stage.
- Full suite passes with real `rcodesign` (`python3 tools/test.py dist/XePlus-Graphics-0.0.6.pkg`): 58 signed Mach-O files verified, 560 reconstructed payload files.

## What's different from upstream

- **UHD G4 (`9A78`) caps contract:** [`tools/g4_caps.json`](tools/g4_caps.json) and [`tools/test_g4_caps.py`](tools/test_g4_caps.py) verify the 48 EU / 6-bank / 2880 KiB L3 / 384 KiB URB shape against the signed payloads.
- **Optional Metal 14+ / Vulkan (MoltenVK) shim:** [`extras/mtl-compat/`](extras/mtl-compat/README.md) contains a zero-ARC wrapper (`wxeg4_mtl_compat.m`) that re-exports the stock `impostor.dylib` as `impostor_orig.dylib`, implements the 8 macOS 14 `attributeStride:` selectors missing from Big Sur's `AppleIntelTGLGraphicsMTLDriver` (`16.0.32`), resolves the real IORegistry GPU name instead of `Intel(R) TGL Unknown`, sanitizes `MTLComputePipelineDescriptor` hints rejected by `XeCompilerAdapter`, overlaps synchronous compiles via Metal's async entry points, and replaces the upstream per-call `dladdr` descriptor wrappers with `__TEXT`-range fast paths. The same folder carries `bench_mtl_compile.m` for cold/warm library and PSO compile baselines. No private keys or pre-signed binaries are committed. See [`extras/mtl-compat/README.md`](extras/mtl-compat/README.md) to build and sign it with your own `AMFIAnchor` CA.

## Requirements & install

- OpenCore with **Lilu 1.7.2+**, matching [XePlus](https://github.com/tsuchinaka/XePlus) (`0.0.6`), [AMFIAnchor](https://github.com/b00t0x/AMFIAnchor/releases/latest), and `AMFIAnchorInjector.kext`.
- `csr-active-config = 03080000` (`0x803`). Full SIP is not supported.
- macOS Big Sur (`11.7.11`), Monterey (`12.7.6`), Ventura (`13.7.8`), Sonoma (`14.8.9`), Sequoia (`15.8.x`), or Tahoe (`26.7+`).

Run `XePlus-Graphics-0.0.6.pkg` on macOS and reboot. For a clean install before Setup Assistant, place `AutoPkg-Assets.pkg` in `Library/Packages/` on your macOS USB installer with `AutoPkgInstaller 1.0.4` and `csr-active-config = 030A0000` (`0xA03`).

To uninstall:

```sh
sudo bash uninstall.sh
```

## Build & test

Needs macOS, Xcode CLT, and Python 3.10+ (plus Node.js and `rcodesign` 0.29.0 for full verification). Uses the checked-in signed payloads; no Apple downloads or signing keys needed.

```sh
python3 tools/build.py
python3 tools/test.py dist/XePlus-Graphics-0.0.6.pkg
```

Pass `--autopkg` to build `dist/autopkg/AutoPkg-Assets.pkg`.

## Credits

Upstream packaging and signed payloads by [b00t0x/WhateverXe-Graphics](https://github.com/b00t0x/WhateverXe-Graphics). See [THIRD_PARTY.md](THIRD_PARTY.md) and [LICENSE.txt](LICENSE.txt).
