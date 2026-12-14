# va-compat — AVD VA-driver companion (WIP skeleton)

Goal: hardware VP9 decode on Tiger Lake (`8086:9A78`) under macOS, where
VideoToolbox currently reports `VTIsHardwareDecodeSupported(VP9) = false`
(measured; H264/HEVC are true). Linux iHD decodes VP9 on VCS0 on the same
silicon.

## Architecture (planned, mirroring the Metal impostor in `mtl-compat/`)

Replace `/Library/GPUBundles/AppleIntelTGLGraphicsVADriver.bundle/Contents/MacOS/AppleIntelTGLGraphicsVADriver`
with this impostor dylib via the AMFIAnchor `wxeg4` trust gates (see
`mtl-compat/install-mtl-compat.sh`). The original binary sits beside it as
`impostor_orig.dylib`; unknown/new requests delegate to it. VP9 requests are
intercepted and serviced by the Gen12 HCP builders in `../media-compat/`
(audited against iHD, see that directory's README).

## Contract map (measured 2026-12-14)

Call chain for hardware decode on this stack:

```
Browser/VideoToolbox
  -> VTDecoderXPCService
     -> AppleGVAVPXDecoder (plug-in; gated by IORegistryRequiredKey
        "IOGVAXDecode"; factory GVACODEC_VTDecoder_CreateInstance)
        -> AppleGVA (C++, dynamic resolution only)
           -> dlsym("AVD_CreateAVDAccelerator") on the VA driver bundle
              -> IOAccel (kernel accelerator)
```

- AppleGVA exports only the AVF C API (`_AVFCODEC_*`, `_AVFPixelProcess_*` —
  full list in `XePlus-Lab/research/applegva-symbols.txt`, extracted by
  `XePlus-Lab/tools/cacheparse.py` parsing the cryptex dyld cache).
  It imports **no** AVD/IOAccel symbols statically (355 undefined checked);
  everything GPU is resolved dynamically.
- There is **no VP9 stream-decoder class** in AppleGVA on Intel (classes are
  H264/MPEG/VC1) and the GPU publishes no `IOGVAVP9Decode` /
  `IOGVAVP9DecodeCapabilities` registry keys (the Apple-Silicon path).
  Codec-specific registry admission in XePlus (`-wex-vp9` →
  `IOGVAXDecode=2`) is measured insufficient on its own (2026-12-14 boot test).
- VA driver exports (dlsym-verified): `AVD_CreateAVDAccelerator`,
  `AVD_DestroyAVDAccelerator`. Disassembly (file VA 0x2B903): signature
  `int (void **out, const void *opts, void *ctx)`; `*out` NULLed first,
  a 0x90-byte accelerator object is allocated whose first field points to a
  0x38-byte copy of `opts[0..0x28)`; returns 7 on allocation failure.
  Its AVD strings are encoder/VPE contexts — no decode-config surface found.

## Unknowns blocking real interception

1. AVD config/context object layouts (method slots for create-config,
   begin-frame, execute, destroy) — the accelerator object carries a
   16-entry method table at +0x08..+0x80, statically classified in
   `XePlus-Lab/research/avd-method-slots.txt` (CreateDriver +0x08,
   Destroy +0x10, CreateContext-class +0x18 via IOConnectCallStructMethod,
   ScheduleAVDCommands +0x58, Set/GetDriverParameter +0x78/+0x80, rest
   internal helpers). Remaining unknowns: per-method argument layouts
   (map via the impostor's `/tmp/xeguc_avd.log` probe on a test install,
   contrasting H264 creates) and the opts→config field semantics
   (`AVD_CreateAVDAccelerator(void **out, const void *opts, void *ctx)`
   copies opts[0..0x28) into a 0x38-byte config; caller-side opts are
   flag/ptr/flag/zeros, codec travels via ctx). Interception design:
   wrap slots +0x18/+0x20/+0x58 post-create, route VP9 contexts to the
   companion, pass everything else through.
2. Whether the stock VA driver contains a usable VP9 VLD pipeline behind
   profile gating (opcode-immediate scan inconclusive; needs disassembly).
   The create function's 15/13/4/5-entry template tables (VA 0x754D00+)
   turned out to be per-slot resource-template lists (NV12/P010/rawb/Y16V
   descriptors), not codec factories — there is no VP9 slot to swap.
   Likewise the PluginConnect "codec" gate on `this+0x428` is really a
   GPU-family allowlist (`0x1080000 | familyBits`, families HD4000..ICL
   from legacy `__DATA` descriptor tables; TGL absent there and selected
   via the modern IOAccel path, likely sharing ICL's 0x80 bit behind the
   single-value `0x1080080` accept). Codec choice lives in the ctx
   argument to `AVD_CreateAVDAccelerator`, to be mapped via the impostor's
   opts logger on a test install.
3. HuC authentication (iHD VP9 decode uses HuC copy packets for
   segment/probability resets). XeGuC side bring-up is implemented behind
   `-wex-g15-huc` (default off, unvalidated until a boot with the arg).

## Layer map (where VP9 is refused, measured 2026-12-14)

- **L1 VideoToolbox matching (client process):** `VTIsHardwareDecodeSupported(VP9)`
  and `VTDecompressionSessionCreate` fail (`-12906`, no service spawn) even
  with `IOGVAXDecode=2` published and a proper `vpcC` format description.
  Exact mechanism (disassembly + runtime readback): the matching engine's
  factory enumeration special-cases vp09/qvp9 — when gate byte
  `0x7ff843e44f40 == 0` it requires BOOL option
  **`AllowAlternateDecoderSelection`** in the matching options, else
  returns `-12906` with zero factories. The gate setter is dead code on
  Intel (its sentinel initializes to 0, never -1; no callers in the image;
  runtime readback confirms both gate bytes stay 0 in client processes
  even after successful H264 sessions). `VTIsHardwareDecodeSupported`
  never sets the option, and browsers creating sessions don't either —
  so VP9 hardware matching is closed on Intel by design, independent of
  registry caps. Passing the option manually (probe) moves failure to
  L3. The subtype allowlist itself includes vp09/qvp9 explicitly.
  Staged caps publication (`9f6631b`) therefore likely does **not** flip
  `VTIsHardwareDecodeSupported`; its role is the downstream L3 check.
- **L2 GVAX factory:** `GVACODEC_VTDecoder_CreateInstance` succeeds
  standalone (in-process probe, rc=0) — not the refusal point.
- **L3 AppleGVA:** `AVFCODEC2_CreateMediaAcceleratorInterface` succeeds
  standalone. With L1 bypassed manually, the VP9 flow constructor
  (codec 16, 0x5038-byte physical accelerator) runs and logs burst sizes,
  then fails in createContext — traced to renderer selection: without a
  metalId, `0x5a001c`'s registry-ID filter (`0x59fbac`, renderer+0x458)
  matches nothing, the GPUInfo vector stays empty, and the driver is
  never even dlopened (load-probe impostor: no LOADED line for VP9,
  LOADED+CREATE for H264 same process). **Setting CFPreferences
  `com.apple.AppleGVA` `gvaMetalId` = IntelAccelerator registry ID
  (0x100000450)** — read by GVAX StartSession into flow config — makes
  session creation succeed (0 ok=1, repeatedly measured). Decode then
  fails `-12902`: GVAX SetProperty type mismatch (CFString-mode
  property global 0x3328 / CFNumber property 0x3330, the latter
  forwarded as "prty"). The caps query (flow vtable +0x20, HEVC twin
  identical) requires both `IOGVAVP9Decode` and
  `IOGVAVP9DecodeCapabilities` and copies `VTSupportedProfileArray`
  out, but is not consulted on the session-create path; staged caps
  publication should not be expected to unblock sessions.
- **L4 AVD_Create (VA driver):** reached only for H264 (lazy, first decode).
  VP9 still never reaches it: decode dies in GVAX property handling
  before submission. Companion context here remains necessary but
  unreachable until L3 decode passes.
- **L5 HuC:** required for VP9 buffer resets (iHD); XeGuC bring-up staged
  behind `-wex-g15-huc`, unvalidated.

`gvax_factory_stub.cpp` is the L2 interception skeleton (factory
passthrough + logging). The GVAX bundle lives on the sealed system
volume, so installing it likely needs a Cryptex-safe route — unlike the
`/Library/GPUBundles` VA driver. Active fronts in order: L3
createContext template/format lookups (why the VP9 container lacks the
0x1000 template / 'rawb' key / fmt pair), then L4 companion context,
then L5 HuC.

## Status

Skeleton only (`avd_impostor.cpp` + `gvax_factory_stub.cpp` compile and
pass through). Not installed, not signed for distribution, no behavioural
change.
