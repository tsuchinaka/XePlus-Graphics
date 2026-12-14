# va-compat — Tahoe VP9 VA-driver adapter

`tgl_vp9_adapter.cpp` is the source of the VA bundle executable shipped in the
Tahoe payload (`payloads/Tahoe/Library/GPUBundles/AppleIntelTGLGraphicsVADriver.bundle/Contents/MacOS/AppleIntelTGLGraphicsVADriver`).
It adds hardware VP9 decode on Tiger Lake under Tahoe by combining the
original Tiger Lake VA driver with Tahoe's system Ice Lake VA driver:

- The original TGL VA driver and its `TGLVA`/`P` companions are kept byte-identical
  under `Contents/Resources/Donor/` and serve every non-VP9 session
  (H.264, HEVC, and all existing driver behavior).
- On load, the adapter opens Tahoe's
  `/System/Library/Extensions/AppleIntelICLGraphicsVADriver.bundle` (24.5.9 build
  offsets are checked before patching) and creates an ICL twin accelerator.
- The accelerator description returned to AppleGVA is converted from the TGL
  driver's 0x428-entry layout to Tahoe's 0x438-entry layout and the ICL twin's
  VP9 template entry (type `1`, value `0x1000`) is appended.
- The TGL accelerator's session table is wrapped: VP9 sessions (request type
  `1`, value `0x1000`) run on the ICL twin, whose bitstream pool wraps the
  buffer allocated by the TGL driver. The ICL twin's Gen11 HCP VP9 command
  batches are converted to the Gen12 layout (and the twin's HCP vtable commands
  gain the Gen12 control/surface/BSD fields) before submission.
- The ICL hardware-caps query is rewritten from the TGL device ID to the ICL
  device ID accepted by the system ICL driver.
- If the running AppleGVA is not the tested 113.56 build, or the ICL driver
  build does not match the expected offsets, the adapter leaves the VP9 twin
  off and falls back to the stock driver path.

The existing `avd_impostor.cpp` and `gvax_factory_stub.cpp` are earlier
investigation skeletons and are not installed.

## Build and sign

The checked-in Tahoe payload already contains the signed adapter and sealed
bundle. To rebuild it with the XePlus Software Signing chain:

```sh
clang++ -std=c++17 -arch x86_64 -mmacosx-version-min=11.0 -O2 -dynamiclib \
  -fno-omit-frame-pointer -o /tmp/tgl_vp9_adapter.dylib tgl_vp9_adapter.cpp -ldl
codesign --force --sign "XePlus Software Signing" --keychain "$KC" \
  --identifier com.apple.AppleIntelTGLGraphicsVADriver --timestamp=none /tmp/tgl_vp9_adapter.dylib
# replace Contents/MacOS/AppleIntelTGLGraphicsVADriver in the Tahoe VA bundle
codesign --force --sign "XePlus Software Signing" --keychain "$KC" --timestamp=none \
  payloads/Tahoe/Library/GPUBundles/AppleIntelTGLGraphicsVADriver.bundle
```

The bundle's `Contents/Resources/Donor/{AppleIntelTGLGraphicsVADriver.orig,TGLVA,P}`
must remain the untouched MOD-signed donor binaries. The signed adapter hash and
source hash are recorded in `docs/payload-provenance.json` under
`tahoe_vp9_adapter`.

## Provenance

The VP9 twin-routing and Gen11-to-Gen12 HCP conversion approach follows
NootedYellow `tools/nyva` (umeow0716), licensed under the Thou Shalt Not Profit
License 1.0; see `THIRD_PARTY.md` and `docs/SOURCES.md`.
