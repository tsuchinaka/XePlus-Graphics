# Changelog

## Unreleased

## 0.0.6

Use with XePlus 0.0.6 (0.0.4+ compatible).

> **Hardware test warning:** This release has only been tested on an **HP 240 G8** with an **Intel Core i3-1115G4** and **Intel UHD Graphics G4 (`8086:9A78`)**. Other GPUs, CPUs, laptops, and configurations are untested; use at your own risk.

The package installs the same drivers as 0.0.5. The changes below are in the optional `extras/mtl-compat` shim, which you build, sign and install yourself.

### Added

- `extras/mtl-compat/wxeg4_mtl_compat.m`: add a `newTextureViewWithDescriptor:` adapter on `MTLIGAccelTexture` for macOS 26 SDK clients, mapping the public descriptor fields to the working legacy swizzle selector and returning `nil` instead of throwing for malformed or incompatible requests.

### Fixed

- `extras/mtl-compat/wxeg4_mtl_compat.m`: normalize legacy `MTLIGAccel*` capability getters that could throw (`supportsPlacementSparse`) or claim features the 16.0.32 driver cannot create (`supportsSharedTextureHandles`, binary archives/libraries, dynamic libraries, CMP/GFX indirect command buffers, ray-tracing buffer tables, primitive motion blur) to `NO`; `supportsFamily:`, argument-buffer, tessellation and read-write texture claims are unchanged.

## 0.0.5

Use with XePlus 0.0.5 (0.0.4+ compatible).

> **Hardware test warning:** This release has only been tested on an **HP 240 G8** with an **Intel Core i3-1115G4** and **Intel UHD Graphics G4 (`8086:9A78`)**. Other GPUs, CPUs, laptops, and configurations are untested; use at your own risk.

### Highlights

- **Hardened VP9 multi-session decode (up to 8K):** updated `va-compat` and `media-compat` multi-session adapter handling and aligned Gen12 AV1 AVP filter defaults.
- **Async Metal render PSO overhaul (`mtl-compat`):** fixed priority inversion, unified the async render and compute/sync-render compile budget, switched waits to `dispatch_group_t`, added `skip` mode and per-encoder PSO state deduplication, and added a byte-budgeted IOSurface texture cache.

### Changed

- `extras/va-compat`, `extras/media-compat`: harden VP9 multi-session adapter up to 8K and align Gen12 AV1 AVP filter defaults (`c802911`).
- `extras/mtl-compat/wxeg4_mtl_compat.m`: dispatch queued async render PSO submissions onto a `QOS_CLASS_USER_INITIATED` concurrent queue (avoiding `QOS_CLASS_UTILITY` starvation and XPC QoS downgrades under load), unify async render and compute/sync-render concurrency under one `hw.physicalcpu` in-flight budget, and promote/start still-queued pending PSOs immediately on a waiter's thread when needed.
- `extras/mtl-compat/wxeg4_mtl_compat.m`: add opt-in `WXEG4_PSO_ASYNC_MODE=skip` (non-blocking at `setRenderPipelineState:`; skips draws using not-yet-compiled PSOs until ready, with draw wrappers installed only in `skip` mode).
- `extras/mtl-compat/wxeg4_mtl_compat.m`: add per-encoder `setRenderPipelineState:` deduplication (16-slot locked table cleared on `endEncoding`; disable with `WXEG4_STATE_DEDUP=0`).
- `extras/mtl-compat/wxeg4_mtl_compat.m`: defer synchronous render PSO creation asynchronously. `newRenderPipelineStateWithDescriptor:error:` and `newRenderPipelineStateWithDescriptor:options:reflection:error:` (when `options == 0 && reflection == nil`) now return a `Wxeg4PendingRenderPSO` immediately, queue builds bounded to `hw.physicalcpu` (override `WXEG4_PSO_THREADS`, clamped `1..8`) through Metal's async entry point, and resolve on first `setRenderPipelineState:` bind (swizzled) or property access with synchronous retry on failure; `device`/`label`/`setLabel:` work while pending. Nonzero-options/reflection render PSOs, compute PSOs and libraries remain synchronous. Set `WXEG4_PSO_ASYNC_MODE=sync` (or `WXEG4_PSO_ASYNC=0`) to restore synchronous creation.
- `extras/mtl-compat/wxeg4_mtl_compat.m`: cap the IOSurface texture cache at 128 MB total / 32 MB per surface with LRU byte-budget eviction and opt-in `WXEG4_TEX_CACHE_STATS=1` hit/miss/eviction logging.
- `extras/mtl-compat/bench_mtl_compile.m`: sanitize non-identifier characters in `--tag` and add `render_pso_resolve_ms` so deferred async render PSO benchmarks report real compile wait time.
- `extras/mtl-compat/test_mtl_compat.m`: add deferred render-PSO create/bind/render+pixel check; `extras/mtl-compat/README.md` documents the async path and its limits.

### Fixed

- `extras/mtl-compat/wxeg4_mtl_compat.m`: eliminate async PSO priority inversion and mixed-compile oversubscription under CPU load (switched submit queue from `QOS_CLASS_UTILITY` to `QOS_CLASS_USER_INITIATED`, added out-of-order waiter promotion for queued/unstarted pending PSOs, unified the compute/sync-render gate with the async render in-flight budget with sync-waiter priority, switched pending-PSO completion wait from single-signal `dispatch_semaphore_t` to multi-waiter `dispatch_group_t`, and cache-line-aligned queue vs. encoder-dedup locks).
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
