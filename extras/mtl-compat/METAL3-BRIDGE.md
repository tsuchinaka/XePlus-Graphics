# Metal 3.2 API Bridge Plan (`mtl-compat`)

Companion design note for extending [wxeg4_mtl_compat.m](wxeg4_mtl_compat.m) on macOS 15 Sequoia for Tiger Lake-U (`8086:9A78`) running Big Sur's `AppleIntelTGLGraphicsMTLDriver` (`16.0.32`).

## Hardware & Compiler Boundaries on `8086:9A78`
- **Supported by `9A78` silicon**: 48 Gen12 EUs, 64-bit bindless pointers, FP16/DP4A compute, SIMD-group ops, async `BCS0` copies.
- **Not present in `9A78` silicon**: Hardware Ray Tracing (RTUs), Mesh Shaders, XMX ML Tensor engines (Metal 4 `MTLTensor`), TBDR tile shaders.
- **Compiler boundary**: `XeCompilerAdapter` (`16.0.32`) only compiles Metal 2.3 AIR. **Do not** globally spoof `supportsFamily:MTLGPUFamilyMetal3 = YES`.

## Safe Metal 3.0–3.2 Shims to Wire on macOS
1. **Descriptor sanitization** (`wxeg4_mtl3_model.hpp`):
   - Extend `sanitizeRenderDesc` and `sanitizeComputeDesc` to normalize macOS 15 `shaderValidation` (`MTLShaderValidationDefault`) and `supportAdding*BinaryFunctions = NO` on `MTLIGAccel*` devices.
2. **`MTLResidencySet` (Metal 3.2)**:
   - Back an Obj-C `WxeG4ResidencySet` class with `WxeG4MTL3::ResidencySet` (staged `addAllocation:` / `removeAllocation:` / `commit`), and forward `useResidencySet:` on `MTLCommandQueue` / `MTLCommandBuffer` into `useResources:count:usage:` on Metal 2.3 encoders.
3. **`MTLIOCommandQueue` (Metal 3.0 Fast Resource Loading)**:
   - Wrap `dispatch_io` file reads + `MTLBlitCommandEncoder` staging buffer copies into an Obj-C `WxeG4IOCommandQueue`.

## Run CPU Contract Tests (Linux / macOS)

```sh
c++ -std=c++17 -Wall -Wextra -Werror -O2 test_mtl3_model.cpp -o /tmp/test_mtl3_model && /tmp/test_mtl3_model
```
