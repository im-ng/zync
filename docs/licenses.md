---
title: Third-Party Licenses
description: "Third-party components, licenses, and distribution notices for Zync source and compiled Debian packages."
---

# Third-Party Notices

Zync's own source code is licensed under the **Apache License 2.0** (see
[`LICENSE`](https://github.com/im-ng/zync/blob/HEAD/LICENSE)). This file explains the third-party components that
matter for **source distributions** and for **compiled binaries / Debian
packages**.

## Source tree

- **Zync source:** everything under `src/`, `scripts/`, `docs/`, `packaging/`,
  and `.github/` is Zync's own Apache-2.0 work, except for the vendored header
  listed below.
- **Vendored header:** `src/c/nvEncodeAPI.h` is the NVIDIA NVENC API header,
  copyright (c) 2010-2023 NVIDIA Corporation, licensed under the **MIT**
  license. Its copyright and permission notice are preserved at the top of
  the file and reproduced below.
- **Not vendored:** OpenH264, libvpx, libva/libva-drm, libdrm, OpenSSL,
  PipeWire, PAM, libturbojpeg, and glibc are **not** copied into this
  repository. The source build uses their system development packages (for
  example `libopenh264-dev`, `libvpx-dev`, `libva-dev`, `libssl-dev`,
  `libpipewire-0.3-dev`, `libpam0g-dev`, `libturbojpeg0-dev`). Their own
  licenses and notices are supplied by those packages.
- **Removed encoders:** x264 and FFmpeg are not present and are not built.
  `src/video/x264.zig` is Zync-authored dormant-wrapper code and contains no
  x264 source; no x264 C stub is compiled.
- **Binding inputs:** `src/cimport/vpx.h` and `src/cimport/turbojpeg.h` are tiny
  Zync-authored headers that include the system libvpx and libturbojpeg headers
  for build-time `translate-c` bindings. They contain no third-party code; the
  generated bindings compile against the system libraries and are not vendored.
- **Experimental zync-hub (optional):** `src/hub/` is Zync's Apache-2.0 code.
  Building the hub with `-Dhub=true` fetches DVUI (MIT), its wio Wayland
  backend (MIT), and their transitive build dependencies with the Zig package
  manager. They are not vendored here and are not included in Zync's Debian
  package or release artifacts. See `docs/experimental.md` before
  redistributing a hub binary.

If you redistribute the source tree or a source archive, keep `LICENSE`,
`THIRD_PARTY_NOTICES.md`, and the notice in `src/c/nvEncodeAPI.h`.

## Compiled binaries and Debian packages

Zync's binary dynamically links the following system libraries. The Debian
package declares them in `Depends` rather than bundling them. The same
`THIRD_PARTY_NOTICES.md` file, `LICENSE`, and Debian `copyright` file are
installed under `/usr/share/doc/zync/`.

| Component | What it is and how Zync uses it | License | Source tree | Binary / distribution |
| --- | --- | --- | --- | --- |
| OpenH264 | Default CPU H.264 encoder (`src/c/zync_openh264.cpp`; `libopenh264.so`) | BSD-2-Clause (upstream); Debian's OpenH264 source also contains permissive/MPL-2.0 files noted in its package copyright | Not vendored; build needs `libopenh264-dev` | Dynamically linked (`libopenh264-8`); installed from the distribution, not bundled |
| libva / libva-drm / libdrm | VA-API display/driver loader and DRM render-node binding for direct Intel/AMD H.264 encoding (`src/video/hw_vaapi.zig`, `src/c/zync_vaapi.c`) | MIT / Expat (`libdrm` is MIT) | Not vendored; build needs `libva-dev` | Dynamically linked (`libva2`, `libva-drm2` plus `libdrm2` dependency); distribution supplies notices |
| libvpx | Optional VP8 and VP9 encoders (`src/video/libvpx.zig`, `src/video/vp8.zig`, `src/video/vp9.zig`, build-time bindings from `src/cimport/vpx.h`; `libvpx.so`) | BSD-3-Clause | Not vendored; build needs `libvpx-dev` | Dynamically linked (`libvpx9`); used only for `--video vp8` / `--video vp9` |
| libturbojpeg | Optional experimental JPEG tile encoder (`src/video/tile_turbojpeg.zig`, build-time bindings from `src/cimport/turbojpeg.h`; `libturbojpeg.so`) | BSD-3-Clause | Not vendored; build needs `libturbojpeg0-dev` | Dynamically linked when tile support is compiled in; otherwise a Zig stub is built |
| OpenSSL | HTTPS/TLS and certificate handling (`libssl.so`, `libcrypto.so`) | Apache-2.0 | Not vendored; build needs `libssl-dev` | Dynamically linked (`libssl3t64`); OpenSSL's own Apache-2.0 notice applies |
| PipeWire | Screen-capture frame delivery (`libpipewire-0.3.so`) | Expat/MIT and LGPL-2.1+ (mixed source; Debian package copyright documents both) | Not vendored; build needs `libpipewire-0.3-dev` | Dynamically linked system library; distribution supplies full notices |
| PAM | Linux account password checking (`libpam.so`) | BSD-3-Clause or GPL-2.0+ (dual-licensed source); Zync links the system library and does not copy PAM code | Not vendored; build needs `libpam0g-dev` | Dynamically linked system library (`libpam0g`); distribution supplies notices |
| glibc | C runtime (`libc.so.6`) | LGPL-2.1+ | System toolchain | Dynamically linked base system library |
| NVIDIA NVENC | Optional hardware H.264 interface (`src/c/zync_nvenc.c`) | Header: MIT. Runtime driver: proprietary NVIDIA software | Header vendored at `src/c/nvEncodeAPI.h`; no NVIDIA library needed at build time | Header compiled in; `libnvidia-encode.so.1` and `libcuda.so.1` are loaded from the user's installed NVIDIA driver at runtime and are **not** distributed by Zync; requires NVENC API 12.1+ (Linux driver 530.41+) |
| x264 / FFmpeg | Removed H.264/software encoder paths | Not included (GPL/LGPL/GPL builds previously used) | Removed; only Zync's dormant x264 wrapper remains and is never called; no C stub is compiled | Not linked; no x264 or FFmpeg packages in `Depends` |

`libstdc++` and `libgcc_s` are pulled in transitively by some distribution
codec packages (notably OpenH264) under the system toolchain's runtime
exception; Zync itself does not bundle them.

### Distribution checklist

- **Source and license notices:** include `LICENSE`, `THIRD_PARTY_NOTICES.md`,
  `packaging/debian/copyright`, and the preserved MIT header notice in
  `src/c/nvEncodeAPI.h`.
- **Binary / `.deb` release:** include the same notices. The package installs
  them in `/usr/share/doc/zync/` (`copyright`, `LICENSE`, and
  `third-party-notices.md`). Do not delete the notices when repackaging.
- **Bundling or static linking:** this file covers Zync's normal dynamic
  linking from distribution packages. If you bundle or statically link any
  third-party library, include that library's full license text and satisfy
  its notice/source obligations.
- **NVENC:** the NVIDIA runtime driver is supplied by the machine's NVIDIA
  installation and is not redistributed in Zync artifacts.
- **Patents:** copyright licenses above do not grant H.264/AVC patent rights.
  H.264 patent licensing (for example MPEG LA/Via LA terms) is a separate
  consideration for distributing H.264 encoding/decoding capability.

## License texts

### MIT License (NVIDIA `nvEncodeAPI.h`; also libva/libdrm)

```text
Copyright (c) 2010-2023 NVIDIA Corporation

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

### BSD 2-Clause License (OpenH264)

```text
Copyright (c) 2004-2013, 2022 Cisco Systems, Inc.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice,
   this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE
LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.
```

### BSD 3-Clause License (libvpx, libturbojpeg)

```text
Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice,
   this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors
   may be used to endorse or promote products derived from this software
   without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE
LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.
```

libvpx copyright (c) 2010-2023 The WebM Project authors; libturbojpeg is
copyright libjpeg-turbo contributors and is derived from libjpeg by the
Independent JPEG Group.

### Apache License 2.0 (Zync and OpenSSL)

Zync's own source and OpenSSL are licensed under Apache-2.0. The full project
license text is in [`LICENSE`](https://github.com/im-ng/zync/blob/HEAD/LICENSE); OpenSSL's own `LICENSE`/notices are
included in the distribution's `libssl` package.

### System LGPL libraries (PipeWire components, glibc)

Some system runtime libraries are dynamically linked under LGPL-2.1+ terms
(for example glibc and LGPL components of PipeWire). They are supplied as
separate distribution packages rather than bundled with Zync; their complete
license texts are available from those packages (on Debian/Ubuntu, also in
`/usr/share/common-licenses/LGPL-2.1`).
