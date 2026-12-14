# Third-party components

- Apple graphics drivers, OpenCL/Metal compiler components and associated
  resources are Apple/Intel-derived binaries, with modifications for the Xe
  stack. Their existing copyright and resource notices are retained. They are
  not covered by this repository's packaging-tool license.
- AppleIntelTGLCompat source is maintained in
  [WhateverXe](https://github.com/b00t0x/WhateverXe/tree/main/AppleIntelTGLCompat),
  with its BSD-2-Clause source notices. The package includes its compiled form.
- The Tahoe VP9 VA adapter source in extras/va-compat/tgl_vp9_adapter.cpp derives
  its VP9 twin routing and Gen11-to-Gen12 HCP conversion approach from
  [NootedYellow](https://github.com/umeow0716/NootedYellow) tools/nyva
  (umeow0716), licensed under the Thou Shalt Not Profit License 1.0. It is
  compiled into the signed Tahoe VA bundle; its original Tiger Lake donor and
  TGLVA/P companions remain MOD-signed and unchanged.
- AMFIPass 1.4.1 Mod is supplied as an unchanged separate ZIP. It derives from
  AMFIPass distributed by
  [Dortania](https://github.com/dortania/OpenCore-Legacy-Patcher); the modified trust anchor
  matches this package's signing chain. See [source information](docs/SOURCES.md).

This repository's license does not grant additional rights in Apple or other
third-party software.
