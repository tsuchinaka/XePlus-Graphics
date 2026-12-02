# XePlus-Graphics

*Fork of [WhateverXe-Graphics](https://github.com/b00t0x/WhateverXe-Graphics) paired with [XePlus](https://github.com/tsuchinaka/XePlus), adding UHD G4 capability validation and an optional Metal 14+ / Vulkan (MoltenVK) compatibility shim.*

[日本語](README_ja.md)

> [!WARNING]
> **Fork scope notice:** **XePlus-Graphics** ([`tsuchinaka/XePlus-Graphics`](https://github.com/tsuchinaka/XePlus-Graphics), based on upstream [`b00t0x/WhateverXe-Graphics`](https://github.com/b00t0x/WhateverXe-Graphics) `v0.4.6`) and its UHD G4 validation contract have **only been tested on an Intel Tiger Lake-U UHD Graphics G4 (`8086:9A78`, rev `0x01` B0 stepping, Core i3-1115G4) in an HP 240 G8** running macOS 15.8.3 Sequoia alongside [`tsuchinaka/XePlus`](https://github.com/tsuchinaka/XePlus). Other hardware, steppings, and macOS versions have not been tested on this fork — use upstream [`b00t0x/WhateverXe-Graphics`](https://github.com/b00t0x/WhateverXe-Graphics) if you are on different hardware.

Signed graphics drivers and a macOS installer for [XePlus](https://github.com/tsuchinaka/XePlus) / [WhateverXe](https://github.com/b00t0x/WhateverXe). The package installs under `/Library` and rebuilds AuxKC without patching System files or snapshots.
Use matching XePlus / WEX and Graphics versions together. See [XePlus](https://github.com/tsuchinaka/XePlus) for fork changes, supported GPUs, configuration and known issues, and [CHANGELOG](CHANGELOG.md) for upstream package changes.

## Fork changes & findings (HP 240 G8 — Tiger Lake UHD Graphics G4 `8086:9A78` rev `0x01`)

All checked-in signed payloads from upstream `v0.4.6` (`85767ab`) remain **completely untouched** (no binary patching or re-signing of Apple/upstream bundles or `libigc-tgl.dylib`). This fork adds:

- **UHD G4 (`8086:9A78`) capability contract & verification tests:** [`tools/g4_caps.json`](tools/g4_caps.json), [`tools/test_g4_caps.py`](tools/test_g4_caps.py), and documentation in [`docs/SOURCES.md`](docs/SOURCES.md) encoding the Tiger Lake PRM Vol. 4 shape (`1 slice, 3 DSS, 6 native subslices, 48 EU, 6 L3 banks, 384 KiB URB, 2880 KiB L3`) and verifying that the signed payloads stay aligned with the kernel-side caps in [`tsuchinaka/XePlus`](https://github.com/tsuchinaka/XePlus).
- **Optional Metal 14+ / Vulkan (MoltenVK) compatibility shim source & tests (`extras/mtl-compat/`):** [`extras/mtl-compat/`](extras/mtl-compat/README.md) provides a zero-ARC `-O3` direct-`IMP` wrapper (`wxeg4_mtl_compat.m`) that re-exports the untouched upstream `impostor.dylib` as `impostor_orig.dylib` and implements the 8 macOS 14 `attributeStride:` selectors (4 render + 4 compute) plus `_MTLDevice.supportsDynamicAttributeStride -> NO` missing from Big Sur `AppleIntelTGLGraphicsMTLDriver` (`16.0.32`). Requires building and signing with your own `AMFIAnchor` trust root (no private keys or pre-signed binaries are committed).

### Live findings on HP 240 G8 (`i3-1115G4`, `8086:9A78` rev `0x01`, macOS 15.8.3)

- **Compiler & Metal driver caps:** Disassembly of `AppleIntelTGLGraphicsMTLDriver` (`initializeDevice:sharedRef:`) confirmed `48 EU`, `336` threads (`48 × 7`), `1 slice`, `6 subslices`, and `6 L3 banks` already propagate cleanly from kernel `getGPUInfo()` into `libigc-tgl` and `hwCLCaps`.
- **Confirmed architectural limits / non-bugs:** Per-stage thread caps (`546 / 336 / 546 / 336`) match Gen12 LP hardware limits (`GFX12_MAX_THREADS`), and `"Intel(R) TGL Unknown"` (`0x21d28`) is purely cosmetic and does not disable Metal or compiler features.
- **Vulkan / MoltenVK compatibility (`extras/mtl-compat/`):** MoltenVK 1.2.8+ enables `dynamicAttributeStride` on macOS ≥ 14, crashing legacy Big Sur `MTLIGAccel*CommandEncoder` instances with `unrecognized selector sent to instance`. With `wxeg4_mtl_compat.m` signed under `AMFIAnchor` and installed atomically alongside `impostor_orig.dylib` (and `WebKit.GPU` allowlisted in [`tsuchinaka/XePlus`](https://github.com/tsuchinaka/XePlus)), `test_lv_trust`, 9/9 Metal 14 checks, and Vulkan 1.2.280 draws (`libMoltenVK.dylib`) pass system-wide at **404k draws/s** default, **437k draws/s** (`+8.2%`) with `MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS=1`, and **452k draws/s** (`+12.0%`) with `PREFILL=2 + SYNC_SUBMIT=1 + ARGBUF=1`.
- **Shader compilation latency:** On this 2-core CPU, uncached Metal pipeline compilation takes ~0.85–1.5 s per new shader (`makeLibrary` ~250–630 ms + `makeRenderPSO` ~590–870 ms across the Sequoia Metal frontend → `XeCompilerAdapter` `_xe_air_lock` → Big Sur `libigc-tgl`), whereas cached pipelines load in **~0.7 ms** (`0.2 ms + 0.5 ms`). In emulators like Dolphin (Metal), enabling Hybrid Ubershaders + Compile Shaders Before Starting + 1–2 compiler threads eliminates runtime stutter.
- **Verified live workloads (`0.4.6` + `WhateverXe 0.8.7` fork):** Metal 3D/Compute (**286.1 FPS** 1080p 25-tap shader, **537.1 GFLOPS** FP32 FMA, `3072 MB` working set with `framebuffer-unifiedmem`), CoreImage (`0.41 ms/frame` 1080p blur+color), VideoToolbox H.264 1080p HW encode (**47.8–57.0 FPS**), H.264 1080p HW decode (**308–667 FPS**), and HEVC HW decode (`True`) with `0` `.gpuRestart`.

## Requirements

- OpenCore with Lilu 1.7.2 or later, the latest WEX, [AMFIAnchor](https://github.com/b00t0x/AMFIAnchor/releases/latest) and [`AMFIAnchorInjector.kext`](https://github.com/b00t0x/AMFIAnchor/tree/main/Injectors). See the [OpenCore instructions](https://github.com/b00t0x/AMFIAnchor/blob/main/README.md#install-with-opencore).
- SIP setting `csr-active-config=03080000` (`0x803`). Full SIP is unsupported.

| macOS | Required version |
| --- | --- |
| Big Sur | 11.7.11 |
| Monterey | 12.7.6 |
| Ventura | 13.7.8 |
| Sonoma | 14.8.9 |
| Sequoia | 15.8.x |
| Tahoe | 26.7 or newer |

If you use [OCLP](https://github.com/dortania/OpenCore-Legacy-Patcher) for other root patches, load OCLP's AMFIPass after AMFIAnchor and its injector.

## Install

1. Configure OpenCore as described in [WEX](https://github.com/b00t0x/WhateverXe#installation). Restore any older Xe System patch first.
2. Boot the target macOS and open `WhateverXe-Graphics-*.pkg` from [Releases](https://github.com/b00t0x/WhateverXe-Graphics/releases).
3. Restart after installation succeeds. Resolve any reported installation error before restarting.

The installer does not change EFI or SIP. The pkg is unsigned and not notarized. Its modified graphics payloads are signed with the CA trusted by `AMFIAnchorInjector.kext`.

## Automatic installation before Setup Assistant

AutoPkg enables graphics acceleration during a **fresh macOS installation**. It has been tested on Sequoia and Tahoe.

1. Prepare a supported macOS USB installer and download [`AutoPkg-Assets.pkg`](https://github.com/b00t0x/WhateverXe-Graphics/releases/latest/download/AutoPkg-Assets.pkg) from Releases.
2. Copy it into `Library/Packages/` on that USB, keeping the filename. Create the `Packages` folder if it does not exist. To open the hidden `Library` folder, use the following command with your USB's volume name:

   ```sh
   open "/Volumes/Install macOS Tahoe/Library"
   ```

3. Add [AutoPkgInstaller 1.0.4](https://github.com/dortania/OpenCore-Legacy-Patcher/blob/main/payloads/Kexts/Acidanthera/AutoPkgInstaller-v1.0.4-RELEASE.zip) to the OpenCore configuration from [Requirements](#requirements). Set `csr-active-config=030A0000` (`0xA03`), and add `-autopkgbeta` on Tahoe.
4. Install macOS normally. An extra restart applies Graphics before Setup Assistant; the initial USB installer UI is not accelerated.

Do not open AutoPkg manually. Use the standard pkg for existing systems or updates, and do not combine WEX and OCLP AutoPkg assets on one USB. The OCLP application, KDK and MetallibSupportPkg are unnecessary.
`0xA03` allows unapproved kexts to load; removing its extra `0x200` bit later does not necessarily preserve approval.

## Uninstall

Download the latest [`uninstall.sh`](uninstall.sh), run it, then restart:

```sh
sudo bash uninstall.sh
```

This removes Graphics installed by either method and rebuilds AuxKC. It leaves EFI components in place and does not restore an older graphics stack. Installation errors are recorded in `/var/log/install.log`.

## Build

Requires macOS, Xcode command-line tools and Python 3.10+. Verification also needs Node.js and `rcodesign` 0.29.0.

```sh
python3 tools/build.py
python3 tools/test.py dist/WhateverXe-Graphics-0.4.6.pkg
```

For AutoPkg, add `--autopkg` to the build command and test `dist/autopkg/AutoPkg-Assets.pkg`.
Add `--native-history` to the test command to replay released PCI dispatch and GL URB regressions on the extracted payloads; this requires x86_64 execution, either native or through Rosetta.
The builder uses the checked-in signed payloads; it does not fetch Apple originals or require signing keys.

[Source and signing information](docs/SOURCES.md) · [Third-party notices](THIRD_PARTY.md)
