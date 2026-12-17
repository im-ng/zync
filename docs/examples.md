---
title: Examples
description: "Runnable Zync examples and commands: portal probe, authentication check, diagnostics, systemd unit generation, and local development runs."
---

# Examples

There are no standalone examples yet. Zync is a server, so the runnable surfaces are the binary's subcommands.

## What / Why

An example here must demonstrate the product through the real binary. A generic library mini-app would teach the wrong thing, because zync is not a library.

## Core

| Runnable | Purpose | Status |
| -------- | ------- | ------ |
| `zync --help` | Shows the flags that exist today. | ✅ |
| `zync probe --out FILE` | Captures one real frame through the portal. | 🚧 Stage 1 |
| `zync auth check` | Checks a Linux password with PAM. | 🚧 Stage 1 |

```bash
zig build
./zig-out/bin/zync --help
```

## See also

- [Guide](./guide.md) — from checkout to the current CLI.
- [API](./api.md) — the command and flag reference.
