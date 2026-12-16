// Generic code preview for the home landing. HomeLanding.vue imports
// landingCodeHtml from this module; the bootstrap skill replaces
// zync with the project's snake_case module name at copy time.

const lines = [
  'const std = @import("std");',
  'const zync = @import("zync");',
  '',
  'pub fn main(init: std.process.Init) !void {',
  '    const allocator = init.gpa;',
  '    const value = zync.init(allocator);',
  '    std.debug.print("ready: {any}\\n", .{value});',
  '}',
];

export const landingCodeHtml =
  '<pre class="shiki shiki-themes catppuccin-latte catppuccin-mocha" tabindex="0"><code>' +
  lines.join("\n") +
  '</code></pre>';
