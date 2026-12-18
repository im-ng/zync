/* Header-only translate-c input for the optional libvpx bindings. Zig 0.17
 * removed builtin @cImport, so build.zig translates this header at build time
 * when libvpx development headers are available. */
#include <vpx/vpx_encoder.h>
#include <vpx/vp8cx.h>
