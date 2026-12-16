# Font provenance

All fonts are self-hosted and licensed under the SIL Open Font License 1.1
(full text in [`OFL.txt`](./OFL.txt)). Checksums are SHA-256 over the bytes in
this directory; regenerate with `shasum -a 256 *.woff2`.

Fira Code was pinned from the npm registry (`@fontsource/fira-code` latest at
pin time: **5.3.1**). Every jsDelivr URL below was checked to return HTTP 200
with content type `font/woff2` before the file was saved. The downloaded
`fira-code-<subset>-<weight>-normal.woff2` files were renamed to match the
`<family>-<weight>-<subset>.woff2` convention used by the other families.

Bricolage Grotesque, IBM Plex Sans, and JetBrains Mono were copied verbatim
from `/Users/ng/zig-self-learnings/failsafe.zig/docs/public/fonts/` via the
Loom docs font bundle. That project does not record an upstream version; the
families are the fontsource packages `@fontsource/bricolage-grotesque`,
`@fontsource/ibm-plex-sans`, and `@fontsource/jetbrains-mono`. Each weight
filesize-and-checksum pair is identical across weights because the source
bundle ships a variable font under each weight name.

IBM Plex Sans is the prose face for the documentation; Bricolage Grotesque is
used for headings, JetBrains Mono for metadata, and Fira Code for code.

| File | Origin | SHA-256 |
| --- | --- | --- |
| `bricolage-grotesque-400-latin-ext.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/bricolage-grotesque`) | `776f6dcaf03636cd69a5802c94808cc8896c0a66c8e9ce0fe147231b6ee01957` |
| `bricolage-grotesque-400-latin.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/bricolage-grotesque`) | `a79fdb52d4a5c76552452f69202add96e287401fff03d3e8c0e38b4dcb5a99cd` |
| `bricolage-grotesque-600-latin-ext.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/bricolage-grotesque`) | `776f6dcaf03636cd69a5802c94808cc8896c0a66c8e9ce0fe147231b6ee01957` |
| `bricolage-grotesque-600-latin.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/bricolage-grotesque`) | `a79fdb52d4a5c76552452f69202add96e287401fff03d3e8c0e38b4dcb5a99cd` |
| `bricolage-grotesque-700-latin-ext.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/bricolage-grotesque`) | `776f6dcaf03636cd69a5802c94808cc8896c0a66c8e9ce0fe147231b6ee01957` |
| `bricolage-grotesque-700-latin.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/bricolage-grotesque`) | `a79fdb52d4a5c76552452f69202add96e287401fff03d3e8c0e38b4dcb5a99cd` |
| `bricolage-grotesque-800-latin-ext.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/bricolage-grotesque`) | `776f6dcaf03636cd69a5802c94808cc8896c0a66c8e9ce0fe147231b6ee01957` |
| `bricolage-grotesque-800-latin.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/bricolage-grotesque`) | `a79fdb52d4a5c76552452f69202add96e287401fff03d3e8c0e38b4dcb5a99cd` |
| `fira-code-400-latin-ext.woff2` | `https://cdn.jsdelivr.net/npm/@fontsource/fira-code@5.3.1/files/fira-code-latin-ext-400-normal.woff2` | `587dcb11badf47fb0abd0415c12ca57da9ff365f665cede22d6523f1cfd6cc61` |
| `fira-code-400-latin.woff2` | `https://cdn.jsdelivr.net/npm/@fontsource/fira-code@5.3.1/files/fira-code-latin-400-normal.woff2` | `6dc9da171ccea71d525379ee1cbf51d143e31acac330a251bb71b3d6060e687c` |
| `fira-code-500-latin-ext.woff2` | `https://cdn.jsdelivr.net/npm/@fontsource/fira-code@5.3.1/files/fira-code-latin-ext-500-normal.woff2` | `a9dded45ad33708b7138beda29f36b1932eab5fc16d655c99f82dedaa6fd8eef` |
| `fira-code-500-latin.woff2` | `https://cdn.jsdelivr.net/npm/@fontsource/fira-code@5.3.1/files/fira-code-latin-500-normal.woff2` | `9e4da5ad2c147be02544df5a732d22830a82b1e9800dc06267ba656f5c40f7e9` |
| `fira-code-700-latin-ext.woff2` | `https://cdn.jsdelivr.net/npm/@fontsource/fira-code@5.3.1/files/fira-code-latin-ext-700-normal.woff2` | `f7a3c0d506bcae50f35e8a517158992158a182af047ae4398c8c9367dfa1d5ea` |
| `fira-code-700-latin.woff2` | `https://cdn.jsdelivr.net/npm/@fontsource/fira-code@5.3.1/files/fira-code-latin-700-normal.woff2` | `987306692df7c81d1ffa1efc98414dfaae10de5e178cfba8e22e92ad9c872e43` |
| `ibm-plex-sans-400-latin-ext.woff2` | failsafe.zig/Loom docs font bundle (upstream `@fontsource/ibm-plex-sans`) | `d160e20920ae4d6556518d352d3af27a74e9b0de3d8fe17b1c1044fc75aa2f81` |
| `ibm-plex-sans-400-latin.woff2` | failsafe.zig/Loom docs font bundle (upstream `@fontsource/ibm-plex-sans`) | `e2291e842cf5af167122a22881a740c7f2dda7716f1e8cd76680264f4a859470` |
| `ibm-plex-sans-500-latin-ext.woff2` | failsafe.zig/Loom docs font bundle (upstream `@fontsource/ibm-plex-sans`) | `d160e20920ae4d6556518d352d3af27a74e9b0de3d8fe17b1c1044fc75aa2f81` |
| `ibm-plex-sans-500-latin.woff2` | failsafe.zig/Loom docs font bundle (upstream `@fontsource/ibm-plex-sans`) | `e2291e842cf5af167122a22881a740c7f2dda7716f1e8cd76680264f4a859470` |
| `ibm-plex-sans-600-latin-ext.woff2` | failsafe.zig/Loom docs font bundle (upstream `@fontsource/ibm-plex-sans`) | `d160e20920ae4d6556518d352d3af27a74e9b0de3d8fe17b1c1044fc75aa2f81` |
| `ibm-plex-sans-600-latin.woff2` | failsafe.zig/Loom docs font bundle (upstream `@fontsource/ibm-plex-sans`) | `e2291e842cf5af167122a22881a740c7f2dda7716f1e8cd76680264f4a859470` |
| `jetbrains-mono-400-latin-ext.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/jetbrains-mono`) | `db5ff4db83e580426280e9337a58dc57d3a83784a1b03ad80914651594441d52` |
| `jetbrains-mono-400-latin.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/jetbrains-mono`) | `83c005d49d8a6a50474c73a5a36ac0468076e9c4a29da7bdb14995d80560a5be` |
| `jetbrains-mono-500-latin-ext.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/jetbrains-mono`) | `db5ff4db83e580426280e9337a58dc57d3a83784a1b03ad80914651594441d52` |
| `jetbrains-mono-500-latin.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/jetbrains-mono`) | `83c005d49d8a6a50474c73a5a36ac0468076e9c4a29da7bdb14995d80560a5be` |
| `jetbrains-mono-700-latin-ext.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/jetbrains-mono`) | `db5ff4db83e580426280e9337a58dc57d3a83784a1b03ad80914651594441d52` |
| `jetbrains-mono-700-latin.woff2` | failsafe.zig docs font bundle (upstream `@fontsource/jetbrains-mono`) | `83c005d49d8a6a50474c73a5a36ac0468076e9c4a29da7bdb14995d80560a5be` |
| `OFL.txt` | SIL OFL 1.1 text with the IBM Plex Sans and Fira Code copyright headers | see `shasum -a 256 OFL.txt` |
