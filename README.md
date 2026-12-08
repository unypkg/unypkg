# unypkg

> *Universal, pure and minimalist Linux package manager.*

`unypkg` is a POSIX shell and `awk` package manager built around isolated package prefixes, relative RPATH resolution, and atomic generations.

## How It Works

- **Isolated prefixes**: Every package lives under its own versioned directory in `/uny/pkg` without overwriting system files or relying on global library caches.
- **Split packages & subpath installs**: Binary fruits are split into run, development, documentation, and source archives. Single files or subpaths can be extracted without downloading or unpacking unused parts.
- **Atomic generations**: System-wide installs materialize symlink generations under `/uny/ver` and switch `/uny/nux` atomically, with rollback and garbage collection.

## Install

Run as `root` (requires `wget`, `tar`, `grep`, `sed`, and `xz`):

```sh
wget -qO- https://uny.nu/pkg | sh
# or directly from GitHub (uny.nu/pkg redirects here):
wget -qO- https://raw.githubusercontent.com/unypkg/unypkg/release/inst | sh
```

To also install the full build-ready `/uny` rootfs (`trunk`), run:

```sh
unyp install trunk
```

## Components

| Path | Role |
| :--- | :--- |
| `bin/unyp` | Package manager CLI (install, upgrade, remove, autoremove, search, info, sync, rollback, gc, verify). |
| `bin/unyc` | Chroot runner that mounts virtual filesystems and enters `/uny`. |
| `bin/which` | POSIX `which` shim linked into `/uny/nux/bin`. |
| `lib/` | Modular runtime helpers (`core.sh`, `index.sh`, `install.sh`, `help.sh`). |
| `inst` | Standalone bootstrap installer. |

## Quick Usage

- **Update index & install**: `unyp update` then `unyp install <pkg>` (supports `pkg/dev`, `pkg/doc`, `pkg/all`, or subpaths like `pkg/bin/tool`).
- **Bootstrap a rootfs**: `unyp install trunk` (or `sapling` / `seedling`) extracts the base environment into `/uny`.
- **Upgrade & clean up**: `unyp upgrade` updates installed packages while preserving split parts; `unyp autoremove` removes superseded versions (or `unyp gc` when using generations).
- **Self-update**: `unyp uu` installs into `/uny/pkg/unypkg/<branch>/` and updates the `bin` and `lib` symlinks.

## Ecosystem

- **[unypkg/root](https://github.com/unypkg/root)** — *the roots*: bootstrap toolchain and `/uny` base rootfs (`seedling`, `sapling`, `trunk`).
- **[unypkg/tree](https://github.com/unypkg/tree)** — *the branches & buds*: package recipes, build tooling, and harvest indices.
- **[unypkg/fruits](https://github.com/unypkg/fruits)** — *the harvest*: centralized split `.tar.zst` binary packages.
- **[unypkg/unypkg](https://github.com/unypkg/unypkg)** — *the gardener*: `unyp` and `unyc`.
