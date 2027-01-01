# unypkg

> *Universal, pure and minimalist Linux package manager.*

`unypkg` is a pure POSIX `sh` and `awk` package manager built around isolated package prefixes, `$ORIGIN`-relative `DT_RPATH` resolution, split-package installs, and atomic `/uny/nux` generations.

## How It Works

- **Isolated prefixes**: Every package version lives under `/uny/pkg/<pkg>/<ver-rev>` without overwriting system files or relying on global library caches.
- **Split packages & subpath installs**: Binary fruits are split into `run`, optional component/library splits (e.g. `lib`, `lib-gcc`), `dev`, `doc`, and `src` archives. Specific splits (`pkg:lib+run`) or subpaths (`pkg/bin/tool`) can be installed without fetching unused parts.
- **Parallel 3-phase installer & live UX**: Resolves split closure sequentially, downloads/verifies/extracts in a bounded POSIX `sh` worker pool (`-j <N>`, default `min(nproc, 4)`), and runs hooks in bottom-up topological order after atomic `/uny/nux` activation. On TTYs, renders a flicker-free, fixed-height phase-weighted progress bar with `(owner)`/`(shared)` tags and a clean flat dependency summary.
- **Multi-repo & private authenticated channels**: Optional plain `key=value` repo definitions in `/etc/unyp/repos.d/*.conf` (lexical order; falls back to public `tree.unypkg.org` when empty). Supports `https://` with owner-only (`0400`/`0600`) Bearer `token_file` passed exclusively via `curl --config -`, per-repo `ETag`/`304` polling under `/var/cache/unyp/repos/<name>/`, resumable `-C -` / `416` retry fruit downloads, Day-0 `file://` local channels, cross-repo dependency resolution, and post-activation `uny/post-install.sh` hooks.
- **Signed anti-rollback indices**: Verifies `fresh-fruits.idx.minisig` against `keys/current.pub` (with `keys/next.pub` rotation fallback) and rejects stale timestamps unless `--allow-downgrade` is passed.
- **Atomic generations**: Materializes symlink generations under `/uny/ver` and switches `/uny/nux` atomically, with `rollback`, `clean` (GC + autoremove), and `verify` (symlinks, shared libs, `PT_INTERP`, `$ORIGIN` RPATHs, and split deps).

## Install

Run as `root` (requires `wget`, `tar`, `grep`, `sed`, and `xz`):

```sh
wget -qO- https://uny.nu/pkg | sh
# or directly from GitHub (uny.nu/pkg redirects here):
wget -qO- https://raw.githubusercontent.com/unypkg/unypkg/release/inst | sh
```

To also install the full build-ready `/uny` rootfs (`trunk`):

```sh
unyp install trunk
```

## Components

| Path | Role |
| :--- | :--- |
| `bin/unyp` | Package manager CLI (`install`, `update`, `refresh`, `remove`, `search`, `info`, `repo`, `sync`, `rollback`, `clean`, `verify`, `status`, `list`, `uu`). |
| `bin/unyc` | Chroot runner that mounts virtual filesystems and enters `/uny`. |
| `bin/which`, `bin/ldd` | POSIX helper shims. |
| `lib/` | Modular runtime helpers (`core.sh`, `index.sh`, `install.sh`, `help.sh`). |
| `keys/` | Minisign public keys (`current.pub`, `next.pub`) for index verification. |
| `inst` | Standalone bootstrap installer. |

## Quick Usage

- **Update & upgrade**: `unyp update` (or `unyp u`) self-updates `unypkg`, refreshes signed indices, and upgrades installed packages while preserving splits. Read-only commands (`search`, `info`, `list`, `status`, `verify`) work as non-root.
- **Install**: `unyp install <pkg>` (or `unyp i`); supports `<pkg>:<split1>+<split2>`, `<pkg>/dev|doc|src|all`, `<pkg>/<subpath>`, and `.../nd`.
- **Flags**: `-v`/`--verbose` (show already-installed deps), `-j`/`--jobs <N>` (parallel workers), `--offline`, `--allow-downgrade`, `-V`/`--version`.
- **Generations & health**: `unyp status`, `unyp rollback [gen]`, `unyp clean [keep]`, `unyp verify`.

## Documentation

For repository rules, architecture internals, and CLI UX conventions, see [AGENTS.md](AGENTS.md) and [docs/INDEX.md](docs/INDEX.md).

## Ecosystem

| Repository                                            | Role                                                                                                                    |
| :---------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------- |
| [`unypkg/root`](https://github.com/unypkg/root)       | _The roots_: bootstrap toolchain and `/uny` base rootfs (`seedling`, `sapling`, `trunk`).                               |
| [`unypkg/tree`](https://github.com/unypkg/tree)       | _The branches & bloom_: split package recipes (`bloom/`), build/DAG tooling (`tend/`), and signed indices (`harvest/`). |
| [`unypkg/pollen`](https://github.com/unypkg/pollen)   | _The pollen_: immutable, reproducible vendored source tarballs (GitHub Releases archive).                               |
| [`unypkg/fruits`](https://github.com/unypkg/fruits)   | _The harvest_: centralized, immutable split `.tar.zst` binary packages and `.sha256` checksums.                         |
| [`unypkg/unypkg`](https://github.com/unypkg/unypkg)   | _The gardener_: pure POSIX `sh` package manager (`unyp`) and chroot runner (`unyc`).                                    |
| [`unypkg/.github`](https://github.com/unypkg/.github) | _Org profile_: GitHub organization banner and profile README.                                                           |
