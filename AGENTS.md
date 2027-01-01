# AGENTS.md — unypkg/unypkg

## Purpose & Boundaries
- **Owns:** Pure POSIX `sh` + `awk` package manager (`bin/unyp`), chroot runner (`bin/unyc`), helper shims (`bin/which`, `bin/ldd`), runtime libraries (`lib/core.sh`, `lib/repos.sh`, `lib/index.sh`, `lib/install.sh`, `lib/help.sh`), bootstrap installer (`inst`), and minisign public keys (`keys/`).
- **Does NOT own:** Bootstrap rootfs builds (`unypkg/root`), package recipes/DAG tooling (`unypkg/tree`), vendored source releases (`unypkg/pollen`), or binary fruit releases (`unypkg/fruits`).

## Engineering Philosophy
- KISS: strict POSIX `sh` (`#!/usr/bin/env sh`) and `awk`. Zero Bashisms — everything must run cleanly under BusyBox `ash` (tested in Alpine CI).
- Ground truth only: never document or depend on unbuilt features.

## Mandatory Verification Commands
Run before committing any change to `bin/`, `lib/`, or `inst`:
```bash
sh -n bin/unyp bin/unyc bin/which bin/ldd lib/*.sh inst
shellcheck -S warning -s sh bin/unyp bin/unyc bin/which bin/ldd lib/*.sh inst
```
CI (`.github/workflows/validate.yml`) also runs a privileged `alpine:3.21` BusyBox `ash` smoke test covering install, split overlay, signatures/anti-rollback, parallel 3-phase installs, `unyp verify`, `lug` bootstrap helpers, and live TTY progress rendering.

## Core Invariants & Non-Obvious Gotchas
- **POSIX `sh` only:** No arrays, `[[ ... ]]`, `local`, or `tee /dev/stdout` inside command substitutions.
- **Signature & anti-rollback enforcement:** `uny_refresh_index` verifies `.minisig` against `keys/current.pub` (with `keys/next.pub` rotation fallback) and rejects stale timestamps or wrong channels unless `--allow-downgrade` is passed. Never swallow `uny_refresh_index` failures.
- **Atomicity:** In the 3-phase installer (`install_packages` → `uny_run_worker_pool` → `uny_materialize_generation` / `uny_run_phase3_hooks`), Phase 2 workers never run pre/post-install hooks and never switch `/uny/nux`. A failed fetch/verify/extract aborts before activation and hooks.
- **Non-root read-only access:** Read-only commands (`search`, `info`, `list`, `status`, `verify`, `--version`) must work without root; mutating commands gate on `uny_require_writable`.
- **Index permissions:** Keep cached index files readable (`0644`) so non-root `unyp search` / `unyp info` work.
- **No `unyp` self-removal:** `unyp remove unypkg` is forbidden; `unyp gc` and `unyp autoremove` skip `unypkg/*`.
- **Live TTY hygiene:** Guard ANSI cursor-up / synchronized output (`\033[?2026h`/`l`) and diff-skip unchanged frames with `cmp -s` so non-TTY/dumb terminals stay clean.

## Documentation & Context Maintenance
- Always read [docs/INDEX.md](docs/INDEX.md) first when touching a subsystem, then load only the specific `docs/*.md` file you need.
- Whenever architecture, CLI commands/flags, UX rendering, or invariants change, **propose updates to `AGENTS.md`, the relevant `docs/*.md`, and `docs/INDEX.md` in your final message** (do not auto-update them unless explicitly asked).
