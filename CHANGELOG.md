# Changelog

## 0.0.4

Use with XePlus 0.0.4.

> **Hardware test warning:** This release has only been tested on an **HP 240 G8** with an **Intel Core i3-1115G4** and **Intel UHD Graphics G4 (`8086:9A78`)**. Other GPUs, CPUs, laptops, and configurations are untested; use at your own risk.

### Highlights

- **Sandboxed Tahoe VP9 adapter:** the Tahoe VA bundle adapter now embeds its donor VA driver, `TGLVA` and `P` images in `__TEXT` sections and maps them itself. `com.apple.WebKit.GPU` cannot `mmap` the donor files under `/Library/GPUBundles`, so VP9 sessions and their hardware HCP submissions now work in sandboxed WebGL/video clients as well as `VTDecoderXPCService`.
- **Metal shim hot-path updates:** per-process IOSurface-backed `MTLTexture` cache, split `wait=`/`work=` slow-PSO timings for compile-gate diagnosis, and documentation aligned with XePlus 0.0.4's generic signed GPU-bundle access policy.

### Added

- `extras/va-compat/tgl_vp9_adapter.cpp`: embed the untouched donor `AppleIntelTGLGraphicsVADriver.orig`, `TGLVA` and `P` in `__TEXT` sections (`__xe_donor`, `__xe_tglva`, `__xe_p`) and load them through the adapter's own dyld/rebasing/TLS loader, resolving local `dyld`/`dladdr`/`dlopen`/`dlsym` calls to the embedded images before running their initializers. The donor files remain present and byte-identical under `Contents/Resources/Donor/` for provenance.

### Changed

- `extras/mtl-compat/wxeg4_mtl_compat.m`: split slow-PSO diagnostics into `wait=` (time queued on the PSO gate) and `work=` (async submission plus completion wait), so gate contention is not mistaken for compile time.
- `extras/mtl-compat/wxeg4_mtl_compat.m`: cache IOSurface-backed `MTLTexture` wrappers per process (bounded 16 entries, keyed by device, IOSurface ID, plane and full texture descriptor). Recycled IOSurface pools in WindowServer and Chromium reuse one texture instead of `IOAccelResourceCreate`/`ioAccelResourceFinalize` kernel round trips every frame. Set `WXEG4_TEX_CACHE=0` to disable.
- `extras/mtl-compat/test_mtl_compat.m`: cover IOSurface texture reuse/rendering and descriptor keying (requires `-framework IOSurface`).
- `extras/mtl-compat/README.md`: document that XePlus 0.0.4's generic GPU-bundle policy admits any validly signed client without a per-app allowlist.

### Fixed

- `com.apple.WebKit.GPU`: VP9 hardware decode submissions no longer fail when the sandbox denies mapping the donor VA companion files; the signed Tahoe VA adapter maps the embedded copies instead (verified in sandboxed `WebKit.GPU` and `VTDecoderXPCService`).

## 0.0.3

Use with XePlus 0.0.4. The signed GPU payloads in `payloads/` are byte-identical to 0.0.2; this release updates the optional Metal shim sources, documentation and compile-time tooling.

### Added

- Add `extras/mtl-compat/bench_mtl_compile.m`, a repeatable Metal compile-time baseline for the legacy Tiger Lake stack: device creation, first library compile in a fresh process (MTLCompilerService start, adapter/IGC load and source compile), same-source library cache hit, warm unique library compiles, first compute PSO, in-process PSO cache hit, unique compute PSO batch across worker threads, and render PSOs. `--json` emits one machine-readable line; reusing `--tag` measures cross-process Metal disk-cache hits.
- Document the retail macOS `MTLCompilerService` sandbox denials for `/Library/GPUBundles/XeCompilerAdapter.bundle` as expected sandbox-extension probe retries rather than compile failures.

### Changed

- `extras/mtl-compat/wxeg4_mtl_compat.m`: install fast `_descriptorPrivate` wrappers for render pass, render pipeline and render pipeline color attachment descriptors. They call the original IMPs and only copy/fix up the descriptor when the return address is inside the `AppleIntelTGLGraphicsMTLDriver` `__TEXT` range, removing the upstream per-call `dladdr`/`strlen`/`strcmp` symbolication from the descriptor hot path.
- Cache the IOSurface texture-logging process-name check once per process instead of calling `getprogname`/`strcmp` on every IOSurface texture creation.
- `extras/mtl-compat/README.md`: add `-framework IOSurface` to the shim build command, document the fast wrappers, the compile-overlap behavior and `bench_mtl_compile`.

## 0.0.2

Use with XePlus 0.0.4.

> **Hardware test warning:** This release has only been tested on an **HP 240 G8** with an **Intel Core i3-1115G4** and **Intel UHD Graphics G4 (`8086:9A78`)**. Other GPUs, CPUs, laptops, and configurations are untested; use at your own risk.

### Highlights

- **Tahoe VP9 hardware decode:** the Tahoe VA bundle routes VP9 sessions to Tahoe's system Ice Lake VA driver with Gen11-to-Gen12 HCP conversion while keeping the original Tiger Lake VA driver for H.264/HEVC.
- **Tahoe Metal compute stability:** the Tahoe MTL driver carries the WhateverXe #331/#239 compute patches in the `mtlcompute` provenance stage, re-signed with the XePlus Software Signing chain.
- **Cleaner driver upgrades:** the installer clears per-user Metal shader caches so shaders rebuild against the updated bundles.

### Added

- Add hardware VP9 decode support on Tahoe through a signed VA-driver adapter: the original Tiger Lake VA driver remains the donor for H.264/HEVC, while VP9 sessions route to Tahoe's system Ice Lake VA driver with Gen11-to-Gen12 HCP command conversion and an appended VP9 template entry. VideoToolbox reports `VTIsHardwareDecodeSupported(VP9) = true` after `VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)`. The adapter checks the tested AppleGVA and Ice Lake driver builds and falls back to the stock Tiger Lake driver otherwise.
- Apply WhateverXe #331/#239 Metal compute patches to the Tahoe MTL driver (`mtlcompute` provenance stage): binding-table prefetch count 0, `STATE_BASE_ADDRESS` in 3D mode with cache invalidate after SBA, SBA emitted on every compute dispatch, and fused Winograd fp16 variants excluded. Re-signed with the XePlus Software Signing chain; all other OS payloads remain byte-identical to upstream.

### Fixed

- Clear per-user Metal shader caches (`com.apple.metal`, `com.apple.metalfe`, `com.apple.gpuarchiver`) for `_windowserver` and the console user during macOS Installer `postinstall` so shaders rebuild cleanly for the updated graphics bundles after reboot.

### Compatibility & notes

- Use with XePlus 0.0.4. Hardware VP9 decode on Tahoe also requires boot-arg `-wex-vp9` (which publishes the VP9 decode capabilities from XePlus) and supplemental decoder registration (`VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)`).
- The Tahoe VP9 adapter was validated with AppleGVA 113.56 and system Ice Lake VA driver 24.5.9 (`25G342`); on other builds it falls back to the untouched Tiger Lake donor driver for H.264/HEVC (VP9 disabled).
- VP9 testing covered 8-bit profile 0 4:2:0 content; 10-bit profile 2 is advertised but untested, and live Safari GUI playback has not been separately verified.
- All non-Tahoe OS payloads remain byte-identical to the upstream `0.4.6` signed payloads; the Tahoe MTL and VA bundles carry the XePlus changes above.

## 0.0.1

Initial XePlus-Graphics release (based on WhateverXe-Graphics 0.4.6 signed payloads). Use with XePlus 0.0.1.

### Added

- Renamed the installer package, receipts, and build metadata to `XePlus-Graphics-0.0.1.pkg` (`com.tsuchinaka.XePlus.*`), while keeping the signed `org.b00t0x.AppleIntelTGLCompat` AuxKC payload ABI intact.
- Added UHD G4 (`8086:9A78`) caps contract (`tools/g4_caps.json`, `tools/test_g4_caps.py`).
- Added optional Metal 14+ / Vulkan (MoltenVK) compatibility shim in `extras/mtl-compat/` (`wxeg4_mtl_compat.m` with `attributeStride:` selectors, real IORegistry GPU name, and `MTLComputePipelineDescriptor` sanitizer).

## 0.4.6

Use with WhateverXe 0.8.7.

### Fixed

- Correct stencil sampling through texture views, including heap-backed, mipmapped and array textures.
- Fix shader compilation failures in MPS pooling and precompiled shader input rejected by the imported compiler backend.
- Fix Metal counter initialization crashes caused by released counter-set metadata.
- Prevent intermittent video-conversion initialization failures.
- Fix crashes and black output during full-screen video conversion.
- Fix native low-latency hardware H.264 encoding on the tested Tiger Lake system on Monterey through Tahoe.

Low-latency H.264 session creation on the tested Alder Lake-H system still fails on Big Sur through Tahoe. Big Sur frame drops and GPU hangs during some video workloads remain unresolved.

## 0.4.5

Update [WhateverXe](https://github.com/b00t0x/WhateverXe/releases) and WhateverXe Graphics together.

### Fixed

- Fix a failure that could interrupt video display when macOS needed to convert an 8-bit or 10-bit video frame to RGB on Big Sur through Tahoe.
- Correct color inaccuracies when scaling and converting video frames, and prevent failed conversions from being displayed as valid frames.

## 0.4.4

Update [WhateverXe](https://github.com/b00t0x/WhateverXe/releases) and WhateverXe Graphics together.

### Fixed

- Fix a regression introduced in 0.4.3 that prevented hardware H.264 encoding on Big Sur through Tahoe.

### Fix from 0.4.3

- Prevent crashes during VideoToolbox image conversion on Big Sur through Tahoe by using CPU processing ([WhateverXe #96](https://github.com/b00t0x/WhateverXe/issues/96)).

### Fixes from 0.4.2

- Preserve firmware display output when WhateverXe is missing or disabled.
- Fix a memory leak in Metal applications ([WhateverXe #47](https://github.com/b00t0x/WhateverXe/issues/47)).
- Fix a video color-conversion issue that could freeze the GPU on Big Sur through Tahoe ([WhateverXe #60](https://github.com/b00t0x/WhateverXe/issues/60)).

## 0.4.1

Use the latest [WhateverXe](https://github.com/b00t0x/WhateverXe/releases) release with this update.

### Fixed

- Update the common graphics compatibility component to recognize compatible macOS kernel updates without requiring an exact build string.

## 0.4.0

Use the latest [WhateverXe](https://github.com/b00t0x/WhateverXe/releases) release with this update.

### Added

- Add experimental automatic Graphics installation before Setup Assistant through upstream AutoPkgInstaller.

### Fixed

- Fix graphics initialization on systems using the new USB-C DisplayPort Alt Mode support.
- Extend driver matching and OpenGL, video and OpenCL acceleration to the additional GPU IDs accepted by WEX.
- Fix Metal and video compatibility with Sequoia and Tahoe updates without requiring an exact OS build match, and ensure the Metal driver can load its bundled dependencies on first use.

## 0.3.2

- Fix OpenGL texture updates and missing geometry for the measured six-bank VS-only and VS/GS URB layouts on Big Sur–Tahoe. Handle all four measured layouts in one rule set while preserving the four/eight-bank corrections.
- Update AppleIntelTGLCompat to 0.6.1 for the experimental panel path in WEX 0.6.1, retaining the 0.5.0 compatibility floor. No GPU IDs are added.
- Reject incompatible payload dependencies before packaging.

## 0.3.1

### Packaging correction

- Correct the AppleIntelTGLCompat dependency metadata that prevented installation of 0.3.0.

### Changes carried over from 0.3.0

- Add graphics payloads for Alder Lake-H/P/U and Raptor Lake-H/P/U, with the updated Compat provider for fixed HDMI/DisplayPort support. Use the latest [WhateverXe](https://github.com/b00t0x/WhateverXe/releases).
- Fix shader compilation failures on Sonoma–Tahoe using the OS-native AIR converter, based on work in [JulioNectar/Hackintosh-XPS13Plus-IrisXe-Tahoe](https://github.com/JulioNectar/Hackintosh-XPS13Plus-IrisXe-Tahoe/tree/0ad1bc5d3b9e73c918be174f791f4d739cde51e9/macos/src).
- Accept compatible compiler updates on Sonoma–Tahoe without requiring an exact UUID match; retain API and image checks and remove the previous converter fallback.

See [WEX compatibility and known issues](https://github.com/b00t0x/WhateverXe#compatibility) for remaining limitations.

## 0.3.0

Use the latest [WhateverXe](https://github.com/b00t0x/WhateverXe/releases) release for the new mobile GPU and fixed TC display support.

### Added

- Add signed graphics payloads for the Alder Lake-H/P/U and Raptor Lake-H/P/U devices accepted by WEX 0.6.0.
- Update the common AppleIntelTGLCompat provider for fixed TC HDMI/DisplayPort and scoped graphics-policy registration.

### Fixed

- Fix shader compilation failures on Sonoma–Tahoe by using the OS-native AIR converter for inputs rejected by the previous converter. This approach was informed by the compiler adapter and LLVM bridge in [JulioNectar/Hackintosh-XPS13Plus-IrisXe-Tahoe](https://github.com/JulioNectar/Hackintosh-XPS13Plus-IrisXe-Tahoe/tree/0ad1bc5d3b9e73c918be174f791f4d739cde51e9/macos/src).
- On Sonoma–Tahoe, accept compatible compiler updates without requiring an exact UUID match. Required API and image checks remain; incompatible inputs fail explicitly instead of falling back to the previous converter.

Sequoia App Store video hangs remain unresolved. See [WEX compatibility and known issues](https://github.com/b00t0x/WhateverXe#compatibility) for hardware coverage and limitations.

## 0.2.0

Works with WEX **0.3.0 or newer** on previously supported GPUs. The newly added GPUs require WEX **0.5.0**; updating both components is recommended.

### Added

- Add graphics drivers for Alder Lake-S support and the additional GPU models accepted by WEX 0.5.0.

### Fixed

- Fix observed Chrome drawing failures and incorrect rendering with antialiasing enabled.
- Correct rendering errors on smaller integrated GPUs.

See the [WEX compatibility and known issues](https://github.com/b00t0x/WhateverXe#compatibility) for tested hardware and remaining limitations.

## 0.1.0

Initial signed graphics package for WhateverXe 0.3.0 or newer, covering Big Sur through Tahoe.
