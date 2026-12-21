# Metal 14+ / Vulkan (MoltenVK) Compatibility Shim (`extras/mtl-compat`)

Optional zero-ARC, direct-`IMP` wrapper for `/Library/GPUBundles/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/impostor.dylib` that fixes `NSInvalidArgumentException` crashes in MoltenVK 1.2.8+ and Metal 14+ apps on macOS 14/15+.

## Root Cause

MoltenVK 1.2.8+ enables `dynamicAttributeStride` whenever `mvkOSVersion() >= 14.0`, and Sequoia's `_MTLDevice.supportsDynamicAttributeStride` returns `YES`. However, the Big Sur `AppleIntelTGLGraphicsMTLDriver` (`16.0.32`) does not implement the 8 macOS 14 `attributeStride:` selectors (4 render `setVertexBuffer*` + 4 compute `setBuffer*`), causing `_MTLCommandEncoder` to throw `unrecognized selector sent to instance`.

## How It Works

- `wxeg4_mtl_compat.m` compiles with `-fno-objc-arc -O3` and links `-Wl,-reexport_library` against `@loader_path/impostor_orig.dylib` so the untouched upstream `impostor.dylib` from `WhateverXe-Graphics` continues handling `BinaryArchive` compatibility and descriptor placement.
- At load time, it validates type encodings and overrides `_MTLDevice.supportsDynamicAttributeStride -> NO`, `_MTLDevice.name` (replacing `"Intel(R) TGL Unknown"` with the real IORegistry `model` or device-id GPU name for both Metal and MoltenVK/Vulkan), `_MTLDevice.newComputePipelineStateWithDescriptor:` (clearing `maxTotalThreadsPerThreadgroup` and `supportIndirectCommandBuffers` on a shallow copy so `XeCompilerAdapter` does not reject MoltenVK/Metal compute pipelines with `"Xe compiler unsupported compute state"`), `_MTLDevice.newRenderPipelineStateWithDescriptor:` (clearing `supportIndirectCommandBuffers` and stripping the macOS 13-15 SPI `MTLPipelineOption` bit `0x40000` passed by `AppleMetalOpenGLRenderer` so `XeCompilerAdapter` does not fail with `"Xe compiler unsupported serialized request"`), and the 8 `attributeStride:` methods on `MTLIGAccelRenderCommandEncoder` / `MTLIGAccelComputeCommandEncoder`, caching `Class` pointers atomically and tail-calling native `IMP`s directly (zero ARC retain/release or string comparisons on the hot path).
- **Fast descriptor wrappers:** `impostor_orig.dylib` wraps `_descriptorPrivate` on `MTLRenderPassDescriptorInternal`, `MTLRenderPipelineDescriptorInternal` and `MTLRenderPipelineColorAttachmentDescriptorInternal`, calling `dladdr`/`strlen`/`strcmp` on every render pass, pipeline descriptor and color attachment access to decide whether the caller is inside `AppleIntelTGLGraphicsMTLDriver`. `wxeg4_mtl_compat.m` resolves the MTLDriver `__TEXT` range once and replaces those wrappers with `wxeg4FastRenderPass` / `wxeg4FastRender` / `wxeg4FastAttachment`, which call the native IMPs and only perform the descriptor copy/fixup when the return address is inside that range.
- **Compile overlap:** synchronous library and pipeline compiles are submitted through Metal's async entry points so they leave `com.apple.MTLCompilerConnectionQueue`, and a unified in-flight queue budget sized to `hw.physicalcpu` (clamped `2..8`, overridable via `WXEG4_PSO_THREADS`) caps concurrent compute + render PSO builds together (giving active sync waiters priority over background queued jobs). Slow-PSO logs separate `wait=` (time queued on that gate) from `work=` (async submission plus completion wait); neither field is a pure IGC backend timing. The IOSurface texture-logging path caches its process-name decision once per process instead of calling `getprogname`/`strcmp` on every texture creation.
- **Deferred render PSO compilation:** `newRenderPipelineStateWithDescriptor:error:` and `newRenderPipelineStateWithDescriptor:options:reflection:error:` (when `options == 0 && reflection == nil`) copy the descriptor (so callers may mutate/reuse it immediately), dispatch submission off the render/UI thread at `QOS_CLASS_USER_INITIATED` (preventing priority inversion and XPC QoS downgrades under CPU load), and return a lightweight `Wxeg4PendingRenderPSO` immediately instead of blocking the caller. Concurrency shares the physical-core budget with compute/sync-render builds so mixed bursts never over-subscribe the compiler on 2C/4T CPUs. In default `proxy` mode, binding or inspecting a still-queued/unstarted pending object immediately promotes and submits it on the caller's thread (inheriting the caller's QoS voucher) instead of waiting behind unrelated speculative builds, then resolves (waits if still compiling, retries synchronously on failure). Opt-in `WXEG4_PSO_ASYNC_MODE=skip` skips draws on encoders whose bound PSO is still compiling (zero-stall pop-in instead of blocking; draw wrappers are installed only when `skip` is set). `label`/`setLabel:` are synchronized and propagate pending label updates on completion; `device` works while pending. Set `WXEG4_PSO_ASYNC_MODE=sync` (or `WXEG4_PSO_ASYNC=0`) to fall back to the synchronous path.
- **Per-encoder PSO state deduplication:** tracks the last bound resolved `MTLRenderPipelineState` per active `MTLIGAccelRenderCommandEncoder` (cleared on `endEncoding` to avoid heap-reuse hazards) and skips redundant consecutive `setRenderPipelineState:` calls. Set `WXEG4_STATE_DEDUP=0` to disable.
- **IOSurface texture cache:** `newTextureWithDescriptor:iosurface:plane:` keeps a bounded 16-entry / 128 MB per-process cache (skipping individual surfaces > 32 MB and evicting LRU entries under byte pressure) keyed by device, IOSurface ID, plane and the full texture descriptor (descriptor selector capability checks are cached once and lookups pre-filter on `surfaceID`). Set `WXEG4_TEX_CACHE=0` to disable, or `WXEG4_TEX_CACHE_STATS=1` to log hit/miss/eviction counts every 1024 lookups. WindowServer and Chromium's Viz/video pipelines needlessly create and release a new IOSurface-backed `MTLTexture` for the same recycled IOSurface every frame, paying `IOSurfaceClientCopyValue` + `IOAccelResourceCreate` on create and `ioAccelResourceFinalize` on release; cache hits skip those kernel round trips (microbench: ~11–21 µs → ~0.1–0.4 µs per create+release).
- **Legacy capability truth patches and macOS 26 texture-view adapter:** on `MTLIGAccel*` devices only, `supportsPlacementSparse` now answers `NO` instead of throwing `NSInvalidArgumentException`, and capability getters that claimed features the 16.0.32 driver cannot instantiate (`supportsSharedTextureHandles`, `supportsBinaryArchives`, `supportsBinaryLibraries`, `supportsDynamicLibraries`, `supportsStatefulDynamicLibraries`, `supportsCMP/GFXIndirectCommandBuffers`, `supportsRayTracingBuffersFromTables`, `supportsPrimitiveMotionBlur`) are normalized to `NO`; `supportsFamily:`, argument-buffer, tessellation and read-write texture claims are unchanged. `MTLIGAccelTexture` gains `newTextureViewWithDescriptor:` (macOS 26), mapping the descriptor's pixel format, texture type, level/slice ranges and swizzle to the working legacy `newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:` selector and returning `nil` (never throwing) for unsupported combinations.
- With [`tsuchinaka/XePlus`](https://github.com/tsuchinaka/XePlus) 0.0.4+ (generic GPU bundle policy), any validly code-signed process—including Safari/`WebKit.GPU` and Chromium/Electron GPU helpers—may read and map the fixed MTL/VA bundle images under `/Library/GPUBundles`; no per-app allowlist entry is needed, and unsigned/invalid signatures remain denied.

## Build, Sign & Install

No private keys or pre-signed binaries are checked into this repository. To use this shim, create your own `AMFIAnchor` code-signing CA (`1.2.840.113635.100.6.22` Apple platform OID) and codeless `AMFIAnchor` injector kext, load it in OpenCore, and sign `build/impostor.dylib` with `rcodesign`.

```sh
mkdir -p build

# 1. Build impostor.dylib re-exporting @loader_path/impostor_orig.dylib
cp /Library/GPUBundles/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/impostor.dylib build/impostor_orig.dylib
clang -arch x86_64 -mmacosx-version-min=11.0 -O3 -fno-objc-arc -dynamiclib \
  -framework Foundation -framework Metal -framework IOKit -framework IOSurface -lobjc \
  -install_name @loader_path/impostor.dylib \
  -Wl,-reexport_library,build/impostor_orig.dylib \
  -o build/impostor.dylib wxeg4_mtl_compat.m
# The linker records the reexported library's id (@rpath/impostor.dylib); point it at the bundle copy:
install_name_tool -change @rpath/impostor.dylib @loader_path/impostor_orig.dylib build/impostor.dylib

# 2. Build verification and benchmark tools
clang -arch x86_64 -O2 -o build/test_lv_trust test_lv_trust.c
codesign -f -s - -o runtime,library build/test_lv_trust
clang -arch x86_64 -O2 -fobjc-arc -framework Foundation -framework Metal -framework IOSurface -lobjc \
  -o build/test_mtl_compat test_mtl_compat.m
clang -arch x86_64 -O2 -fobjc-arc -framework Foundation -framework Metal \
  -o build/bench_mtl_compile bench_mtl_compile.m
clang -arch x86_64 -O2 -o build/vk_draw_test vk_draw_test.c

# 3. Sign build/impostor.dylib with your AMFIAnchor CA using rcodesign (0.29.0)
#    (keep your private keys outside this repo!)
# rcodesign sign --pem-file <leaf+chain.pem> --binary-identifier com.apple.impostor build/impostor.dylib

# 4. Install atomically with 4 fail-closed verification gates (requires reboot after loading your AMFIAnchor injector)
sudo ANCHOR_ID=wxeg4 ./install-mtl-compat.sh
```

To revert to the untouched upstream `impostor.dylib`:

```sh
sudo ./uninstall-mtl-compat.sh
```

## Metal Compile-Time Baseline (`bench_mtl_compile.m`)

`bench_mtl_compile.m` is a CLI probe for the legacy Metal compiler stack. Run it on a quiet system: compiles are CPU-bound and share the two cores with every other running process.

```sh
./build/bench_mtl_compile --libs 3 --pso 4 --render 2 --threads 1
./build/bench_mtl_compile --pso 8 --threads 2 --json
./build/bench_mtl_compile --tag repeatable --libs 0 --pso 1 --render 0   # run twice
```

Phases:

- `device_create`: `MTLCreateSystemDefaultDevice` (loads the Metal driver bundle and this shim).
- `library_first (cold)`: first `newLibraryWithSource:` in a fresh process; includes `MTLCompilerService` launch, XeCompilerAdapter/IGC initialization and the source compile.
- `library_repeat (hit)`: the same source compiled again (Metal library cache hit).
- `library_unique`: fresh source strings after the compiler service is warm.
- `compute_pso_first`: first `newComputePipelineStateWithDescriptor:` (pipeline backend compile).
- `compute_pso_repeat (hit)`: same compute PSO descriptor again (Metal PSO cache hit).
- `compute_batch`: unique compute PSOs from one pre-compiled library, distributed over `--threads N` workers; `compute_batch_wall` is the batch wall time.
- `render_library`, `render_pso_first`, `render_pso`: render library compile and unique render PSO compiles.

`--tag` seeds shader function names and constants. Every run uses a unique default tag so repeated runs compile fresh shaders; passing the same `--tag` twice intentionally exercises the per-process Metal disk cache (the second run's `library_first` and `compute_pso_first` drop to a few milliseconds or below). `--json` prints one compact JSON object for logging or A/B scripts.

Illustrative single run (HP 240 G8, i3-1115G4 / UHD G4, macOS 26.7.3, noisy background — numbers vary with load):

```text
device_create                 620.889 ms
library_first (cold)          112.379 ms
library_repeat (hit)            0.094 ms
library_unique[0]              13.816 ms
compute_pso_first             421.797 ms
compute_pso_repeat (hit)        0.197 ms
compute_batch[0]              129.401 ms
compute_batch_wall            406.818 ms
render_pso_first              351.321 ms
```

## Expected Sandbox Log Lines

Retail macOS only allows `/Library/GPUBundles` in the `com.apple.mtlcompilerservice` sandbox profile inside its `(with-filter (system-attribute apple-internal) ...)` block. Each fresh `MTLCompilerService` therefore logs a handful of violations such as:

```text
Sandbox: MTLCompilerService(1234) deny(1) file-read-data /Library/GPUBundles/XeCompilerAdapter.bundle/Contents/MacOS/adapter.dylib
Sandbox: MTLCompilerService(1234) deny(1) file-map-executable /Library/GPUBundles/XeCompilerAdapter.bundle/Contents/MacOS/libigc-tgl.dylib
```

before the compiler bundle is mapped and the compile succeeds (Metal's host side supplies sandbox-extension tokens for the adapter files). These are probe retries for the non-Apple-internal bundle location, not compile failures, and need no workaround: the profile is on the sealed system volume and the compiler bundle stays in `/Library/GPUBundles`.

## MoltenVK Tuning Notes (Tested on Core i3-1115G4 / UHD G4 `8086:9A78`)

Measured across 60,000 vertex-buffer-rebound indexed draws + 100 synchronous command-buffer round-trips against `libMoltenVK.dylib` (Vulkan 1.2.280):

| Configuration | Draws / sec | Delta |
| --- | ---: | ---: |
| Default | `404,305` | baseline |
| `MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS=1` | `437,646` | `+8.2%` |
| `MVK_CONFIG_PREFILL_METAL_COMMAND_BUFFERS=2` + `SYNC_SUBMIT=1` + `ARGBUF=1` | `452,639` | `+12.0%` |
