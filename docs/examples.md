---
title: Examples
description: "Runnable Zync commands and probes."
---

# Examples

Zync is a server, not a library. Use the real binary:

| Command | Purpose |
| --- | --- |
| `zync --help` | Show flags and subcommands |
| `zync probe --out frame.ppm` | Capture one portal frame |
| `zync auth check` | Check a password through PAM |
| `zync doctor` | Check the session environment |

```bash
zig build
./zig-out/bin/zync --help
printf '%s\n' "$PASSWORD" | ./zig-out/bin/zync auth check
./zig-out/bin/zync probe --out frame.ppm
```

## See also

- [Guide](./guide.md) · [API](./api.md) · [Operations](./operations.md)
