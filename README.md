# unypkg

> *A universal, simple, and classical Linux package manager.*

`unypkg` is a pure POSIX `sh` + `awk` package manager (`unyp`) and chroot runner (`unyc`) designed around isolated `/uny/pkg/<pkg>/<ver-rev>` prefixes, `$ORIGIN/../dep` RPATH resolution (no `patchelf` or global `ldconfig`), and atomic `/uny/ver/` generations.

## Components

- **`bin/unyp`** — installs, upgrades, verifies, and garbage-collects packages from `harvest/fruits.idx` and `unypkg/fruits` (with `/uny/cache/pkg/` caching, `.sha256` verification, and optional `/dev` & `/doc` split installs).
- **`bin/unyc`** — mounts virtual filesystems and enters the `/uny` chroot cleanly.
- **`fn`** — shared POSIX `sh` runtime library and `awk` index parser.

## Ecosystem

- **[`unypkg/root`](https://github.com/unypkg/root)** — *the roots*: bootstrap toolchain and `/uny` base rootfs (`seedling`, `sapling`, `timber`).
- **[`unypkg/tree`](https://github.com/unypkg/tree)** — *the branches & buds*: package recipes (`buds/`), build helpers (`tend/`), and `harvest/fruits.idx`.
- **[`unypkg/fruits`](https://github.com/unypkg/fruits)** — *the harvest*: centralized split `.tar.zst` binary packages (`runtime`, `-dev`, `-doc`).
- **[`unypkg/unypkg`](https://github.com/unypkg/unypkg)** — *the gardener*: `unyp` and `unyc`.
