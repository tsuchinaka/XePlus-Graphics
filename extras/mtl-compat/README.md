# Metal 14+ / Vulkan (MoltenVK) Compatibility Shim (`extras/mtl-compat`)

Optional zero-ARC, direct-`IMP` wrapper for `/Library/GPUBundles/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/impostor.dylib` that fixes `NSInvalidArgumentException` crashes in MoltenVK 1.2.8+ and Metal 14+ apps on macOS 14/15+.

## Root Cause

MoltenVK 1.2.8+ enables `dynamicAttributeStride` whenever `mvkOSVersion() >= 14.0`, and Sequoia's `_MTLDevice.supportsDynamicAttributeStride` returns `YES`. However, the Big Sur `AppleIntelTGLGraphicsMTLDriver` (`16.0.32`) does not implement the 8 macOS 14 `attributeStride:` selectors (4 render `setVertexBuffer*` + 4 compute `setBuffer*`), causing `_MTLCommandEncoder` to throw `unrecognized selector sent to instance`.

## How It Works

- `wxeg4_mtl_compat.m` compiles with `-fno-objc-arc -O3` and links `-Wl,-reexport_library` against `@loader_path/impostor_orig.dylib` so the untouched upstream `impostor.dylib` from `WhateverXe-Graphics` continues handling `BinaryArchive` compatibility and descriptor placement.
- At load time, it validates type encodings and overrides `_MTLDevice.supportsDynamicAttributeStride -> NO`, `_MTLDevice.name` (replacing `"Intel(R) TGL Unknown"` with the real IORegistry `model` or device-id GPU name for both Metal and MoltenVK/Vulkan), `_MTLDevice.newComputePipelineStateWithDescriptor:` (clearing `maxTotalThreadsPerThreadgroup` and `supportIndirectCommandBuffers` on a shallow copy so `XeCompilerAdapter` does not reject MoltenVK/Metal compute pipelines with `"Xe compiler unsupported compute state"`), `_MTLDevice.newRenderPipelineStateWithDescriptor:` (clearing `supportIndirectCommandBuffers` and stripping the macOS 13-15 SPI `MTLPipelineOption` bit `0x40000` passed by `AppleMetalOpenGLRenderer` so `XeCompilerAdapter` does not fail with `"Xe compiler unsupported serialized request"`), and the 8 `attributeStride:` methods on `MTLIGAccelRenderCommandEncoder` / `MTLIGAccelComputeCommandEncoder`, caching `Class` pointers atomically and tail-calling native `IMP`s directly (zero ARC retain/release or string comparisons on the hot path).
- When using [`tsuchinaka/XePlus`](https://github.com/tsuchinaka/XePlus) (`commit dfb093a`+), `"impostor_orig.dylib"` and `"CS"` are allowlisted in `kern_xe_data_policy.hpp` so Safari `WebKit.GPU` WebGL loads the bundle cleanly.

## Build, Sign & Install

No private keys or pre-signed binaries are checked into this repository. To use this shim, create your own `AMFIAnchor` code-signing CA (`1.2.840.113635.100.6.22` Apple platform OID) and codeless `AMFIAnchor` injector kext, load it in OpenCore, and sign `build/impostor.dylib` with `rcodesign`.

```sh
mkdir -p build

# 1. Build impostor.dylib re-exporting @loader_path/impostor_orig.dylib
cp /Library/GPUBundles/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/impostor.dylib build/impostor_orig.dylib
clang -arch x86_64 -mmacosx-version-min=11.0 -O3 -fno-objc-arc -dynamiclib \
  -framework Foundation -framework Metal -framework IOKit -lobjc \
  -install_name @loader_path/impostor.dylib \
  -Wl,-reexport_library,build/impostor_orig.dylib \
  -o build/impostor.dylib wxeg4_mtl_compat.m

# 2. Build verification tools
clang -arch x86_64 -O2 -o build/test_lv_trust test_lv_trust.c
codesign -f -s - -o runtime,library build/test_lv_trust
clang -arch x86_64 -O2 -fobjc-arc -framework Foundation -framework Metal -lobjc \
  -o build/test_mtl_compat test_mtl_compat.m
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

## MoltenVK Tuning Notes (Tested on Core i3-1115G4 / UHD G4 `8086:9A78`)

Measured across 60,000 vertex-buffer-rebound indexed draws + 100 synchronous command-buffer round-trips against `libMoltenVK.dylib` (Vulkan 1.2.280):

| Configuration | Draws / sec | Delta |
| --- | ---: | ---: |
| Default | `404,305` | baseline |
| `MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS=1` | `437,646` | `+8.2%` |
| `MVK_CONFIG_PREFILL_METAL_COMMAND_BUFFERS=2` + `SYNC_SUBMIT=1` + `ARGBUF=1` | `452,639` | `+12.0%` |
