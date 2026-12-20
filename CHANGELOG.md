# Changelog

## Unreleased

### Changed

- `extras/mtl-compat/wxeg4_mtl_compat.m`: defer synchronous render PSO creation asynchronously. `newRenderPipelineStateWithDescriptor:error:` now returns a `Wxeg4PendingRenderPSO` immediately, queues builds bounded to the online CPU count through Metal's async entry point, and resolves on first `setRenderPipelineState:` bind (swizzled) or property access with synchronous retry on failure; `device`/`label`/`setLabel:` work while pending. Reflection/options render PSOs, compute PSOs and libraries remain synchronous. Set `WXEG4_PSO_ASYNC=0` to restore synchronous creation.
- `extras/mtl-compat/test_mtl_compat.m`: add deferred render-PSO create/bind/render+pixel check; `extras/mtl-compat/README.md` documents the async path and its limits.

### Fixed

- `extras/mtl-compat/wxeg4_mtl_compat.m`: copy `MTLRenderPipelineDescriptor` when queuing deferred async render PSOs (preventing wrong/corrupted pipelines or crashes when callers reuse/mutate descriptors immediately after returning, reproduced on a 6-PSO burst), synchronize `label`/`setLabel:` and propagate pending labels on completion, record PSO timings before waking waiters, guard `kIOMainPortDefault` with `@available(macOS 12.0, *)` for macOS 11 compatibility, and cache `MTLTextureDescriptor` selector checks plus pre-filter by `surfaceID` in the IOSurface texture cache.
- `extras/mtl-compat/test_mtl_compat.m`: cover immediate descriptor mutation, pending `setLabel:` propagation, and a 6-PSO queued burst exceeding online CPU concurrency.

## 0.0.4

Use with XePlus 0.0.4.

> **Hardware test warning:** This release has only been tested on an **HP 240 G8** with an **Intel Core i3-1115G4** and **Intel UHD Graphics G4 (`8086:9A78`)**. Other GPUs, CPUs, laptops, and configurations are untested; use at your own risk.

### Highlights

- **Sandboxed Tahoe VP9 adapter:** the Tahoe VA adapter embeds donor VA driver, `TGLVA` and `P` images in `__TEXT` sections and maps them itself, so `com.apple.WebKit.GPU` VP9 sessions and hardware HCP submissions work in sandboxed WebGL/video clients as well as `VTDecoderXPCService`.
- **Metal shim updates:** per-process IOSurface-backed `MTLTexture` cache, split `wait=`/`work=` slow-PSO timings, and docs aligned with XePlus's generic signed GPU-bundle policy.

### Added / Changed

- `extras/va-compat/tgl_vp9_adapter.cpp`: embed untouched donor `AppleIntelTGLGraphicsVADriver.orig`, `TGLVA`, `P` in `__TEXT`; donor files stay byte-identical under `Contents/Resources/Donor/`.
- `extras/mtl-compat/wxeg4_mtl_compat.m`: per-process 16-entry IOSurface `MTLTexture` cache (keyed by device, IOSurface ID, plane and full descriptor; `WXEG4_TEX_CACHE=0` disables); slow-PSO diagnostics split into gate `wait=` and submission `work=`; tests and README updated.
- `com.apple.WebKit.GPU`: VP9 hardware decode no longer depends on mapping donor VA companion files denied by sandbox.

## 0.0.3

Use with XePlus 0.0.4; payloads identical to 0.0.2. Added `extras/mtl-compat/bench_mtl_compile.m` (cold/warm library, PSO cache-hit and parallel compile baselines), fast `_descriptorPrivate` wrappers replacing per-call `dladdr`/string symbolication on render pass/pipeline/attachment descriptors, cached IOSurface texture-logging process check, and `-framework IOSurface` build docs.

## 0.0.2

Use with XePlus 0.0.4. Added opt-in VP9 decode support through a Tahoe Ice Lake donor VA adapter with Gen12 HCP command conversion, and aligned payload/docs with XePlus's generic signed GPU-bundle access policy.

## 0.0.1

Initial XePlus-Graphics release: signed Data-volume payloads (`TGLCompat`, Metal/VA bundles), OpenCore/AuxKC package and installer tooling.

## Inherited upstream history

Earlier WhateverXe-Graphics releases `0.1.0`–`0.4.6` are compacted; their payload lineage and notes remain in git history and upstream release notes.
