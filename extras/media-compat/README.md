# Gen12 Media Command Builders (`media-compat`)

Clean-room Tiger Lake (`8086:9A78`, Gen12 `VCS0`) command-buffer builders and CPU contract tests for extending macOS video acceleration beyond the stock `AppleIntelTGLGraphicsVADriver.bundle` (which ships H.264/HEVC/JPEG/MPEG2 decode + AVC VDEnc only):

- **[gen12_vp9_hcp.hpp](gen12_vp9_hcp.hpp)**: Gen12 `HCP` VP9 Profile 0 (8-bit NV12) & Profile 2 (10-bit P010) decode batch builder. Pairs with `XePlus` `-wex-vp9` (`IOGVAXDecode="2"`) for a future `AppleGVAVPXDecoder` VA companion.
- **[gen12_hevc_vdenc.hpp](gen12_hevc_vdenc.hpp)**: Gen12 `VDEnc` + `HCP` HEVC Main / Main10 single-pass encode batch builder.
- **[gen12_av1_avp.hpp](gen12_av1_avp.hpp)**: Gen12 `AVP` AV1 Main (8-bit & 10-bit) decode batch builder for a future macOS 15 `MediaExtension` (`MEVideoDecoder`) or `ffmpeg` `VCS0` hwaccel backend. Note: Gen12 AV1 film-grain synthesis runs as a post-`AVP` compute/Metal pass.

## Run CPU tests (Linux / macOS)

```sh
c++ -std=c++17 -Wall -Wextra -Werror -O2 test_gen12_media.cpp -o /tmp/test_gen12_media && /tmp/test_gen12_media
```

## Status

These headers are **standalone command-buffer builders and CPU-verified contracts** (no signed binaries, no private keys, no live macOS `IOAccelerator` submission yet). Live `VCS0` submission and `MediaExtension` / VA bundle wiring require macOS Xcode CLT and real Tiger Lake hardware validation. The VP9 builder's DW layouts were audited against Intel media-driver's Gen12 HCP definitions and packing (`AddHcpVp9PicStateCmd` et al.) on 2026-12-14; iHD also shows VP9 decode needs HuC copy packets for segment-id/probability resets, which a submitting companion must provide.
