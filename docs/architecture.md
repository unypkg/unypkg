# Architecture — unypkg/unypkg

## Runtime Modules

| File | Responsibility |
| :--- | :--- |
| `bin/unyp` | CLI dispatcher, option parsing, `install_packages`, `system_install_packages`, `unyp_upgrade`, `unyp_remove`, `unyp_sync`, `unyp_rollback`, `unyp_gc`, `unyp_autoremove`, `unyp_verify`, `unyp_status`. |
| `bin/unyc` | Chroot runner: mounts `/dev`, `/dev/pts`, `/proc`, `/sys`, `/run`, `/dev/shm` into `/uny`, selects `PATH` from `/uny/nux/bin` (or `/uny/uny/paths/bin`), and runs `bash --login` in `env -i`. |
| `bin/which`, `bin/ldd` | POSIX helper shims. |
| `lib/core.sh` | Path lookup (`uny_latest_pkg_dir`, `uny_latest_pkg_ver`, `uny_glibc_ld`, `uny_find_zstd`, `uny_find_curl`), ELF detection (`uny_is_elf`), generation materialization & atomic switch (`uny_materialize_generation`, `uny_atomic_switch_gen`), HTTP helper (`uny_http_get`), self-update (`update_unypkg`), shell `PATH` setup (`uny_configure_path`). |
| `lib/index.sh` | Signature & anti-rollback verification (`uny_find_rsign`, `uny_verify_index_file`, `uny_refresh_index`), split tracking (`uny_split_is_installed`, `uny_record_installed_split`), split-closure resolution (`uny_resolve_split_closure`), topo grouping (`uny_group_and_topo_plan`), `search`/`info`. |
| `lib/install.sh` | Spec parsing (`parse_pkg_options`), checksum & archive extraction (`verify_cached_fruit`, `extract_fruit_archive`, `extract_split_fruit`), worker pool (`uny_default_jobs`, `uny_validate_jobs`, `uny_worker_install_unit`, `uny_run_worker_pool`), live progress & summary renderers, `uny_run_phase3_hooks`, `uny_install_rootfs`. |
| `lib/help.sh` | `print_help_unyp` usage text. |
| `inst` | Standalone bootstrap installer (requires `wget`, `tar`, `grep`, `sed`, `xz`). |
| `keys/` | `current.pub` and `next.pub` minisign public keys. |

## On-Disk `/uny` Layout

- `/uny/pkg/<pkg>/<ver-rev>/` — Isolated package prefix (with `meta/splits`, `meta/rdep.<split>`, optional `meta/post-install.sh`, `dep/` symlinks).
- `/uny/ver/<gen>/` — Materialized symlink generation (`<snapshot>-l<N>`), plus `/uny/ver/manifest`, `/uny/ver/local`, and `/uny/ver/fresh-fruits.idx.ts`.
- `/uny/nux` — Symlink pointing to the active `/uny/ver/<gen>` generation; switched atomically by `uny_atomic_switch_gen`.
- `/uny/cache/` — Downloaded `fresh-fruits.idx`, `stored-fruits.idx` (`0644`), and cached fruit tarballs under `/uny/cache/pkg/`.

## 3-Phase Parallel Install Pipeline

1. **Phase 1 (Sequential Resolve & Group):** Parses `<spec>` (supports `<pkg>/<ver>`, `:<split1>+<split2>`, `/dev|doc|src|all`, `/<subpath>`, `/nd`), computes multi-owner map (`<dep>\t<root1>,<root2>,...`), resolves split closure via `uny_resolve_split_closure`, filters out already-installed splits, and groups/topologically orders install units with `uny_group_and_topo_plan`.
2. **Phase 2 (Parallel Fetch, Verify & Extract):** Bounded POSIX `sh` worker pool (`-j <N>` / `UNY_JOBS`, default `min(nproc, 4)`) downloads, checks SHA-256, extracts splits into `/uny/pkg/<pkg>/<ver-rev>`, and records `meta/splits`. Never runs hooks or touches `/uny/nux`.
3. **Phase 3 (Atomic Activate & Hooks):** Materializes the next `/uny/ver/<gen>` generation, atomically flips `/uny/nux`, and runs `post-install.sh` hooks in bottom-up topological order.

## Verification (`unyp verify`)

Checks `/uny/ver` and `/uny/pkg` for:
- Broken symlinks (`broken_symlinks`)
- Missing shared libraries via glibc `ld-linux-*.so* --list` or `ldd` (`missing_libs`)
- Missing `PT_INTERP` paths (`missing_interps`)
- Non-`$ORIGIN` or leaked `/uny/pkg/`, `/uny/build/`, `/uny/sources/` `RPATH`/`RUNPATH` entries (`bad_rpaths`)
- Unsatisfied per-split runtime dependencies from `meta/rdep.<split>` (`missing_splits`)
