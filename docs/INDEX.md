# Docs Index — unypkg/unypkg

## Docs Map

| File | Scope / When to Read |
| :--- | :--- |
| [architecture.md](architecture.md) | Runtime layout (`/uny/pkg`, `/uny/ver`, `/uny/nux`), module responsibilities, signature verification, split-fruit resolution, and 3-phase parallel installer. |
| [cli-ux.md](cli-ux.md) | Terminal output conventions, fixed-height flicker-free TTY progress renderer, phase weighting, multi-owner tags, non-TTY fallback, and flat installed summaries. |

## Context Log (Reverse-Chronological)

- **2027-01-01** — Added vendor-neutral `unyp repo {list|add|rm}` CLI in `lib/repos.sh` / `bin/unyp` / `lib/help.sh` with `--token-stdin` (`0600`), TOFU `<url>/keys/current.pub` auto-fetch, and `--purge` option; extended `tests/test-multirepo.sh` (`1e5cf79`; CI run `53196072095`; `release` fast-forwarded to `main`).
- **2027-01-01** — Added multi-repo `/etc/unyp/repos.d/*.conf` loader (`lib/repos.sh`, zero-config fallback to public `tree.unypkg.org`), strict `0400`/`0600` Bearer token validation fed exclusively via `curl --config -`, per-repo `ETag`/`304` caching under `/var/cache/unyp/repos/<name>/`, `file://` local bootstrap repos, cross-repo index merging & direct archive URL resolution, resumable `-C -` / `416` retry downloads, `uny/post-install.sh` hook execution after `/uny/nux` activation, and `tests/test-multirepo.sh` (`7e6ac28`, `0e20aa2`; CI run `53183101901`).
- **2026-12-28** — Added arch-aware `uny_glibc_loader_name` / `uny_is_glibc_soname` helpers, `/uny/ver/<gen>/glibc` generation dir (exposed at `/uny/nux/glibc`, `glibc`-only invariant), `uny_repair_dep_links` (ABI-compatible relinking + rollback), live `dep/` target protection in `unyp_autoremove`, and `/uny/nux/glibc` checks in `unyp_verify` (`445d58b`).
- **2026-12-19** — Added phase-weighted live progress bar (0–100% weighting) and slow-download byte progress in `lib/install.sh` (`2cd6642`).
- **2026-12-19** — Eliminated live TTY flicker with `cmp -s` diff-skip, per-line `\033[K`, and synchronized output (`\033[?2026h`/`l`) (`f289337`, `7ea335f`).
- **2026-12-19** — Added fixed-height live progress header (`<done>/<total>`), aligned rows, multi-owner dependency tracking (`(owner)`/`(shared)`), and flat `Dependencies installed` block with `0644` index permissions (`b46065d`, `e86d78b`, `4512e97`, `a9e6691`, `9e8c504`).
- **2026-12-19** — Propagated `uny_refresh_index` failure instead of swallowing tampered index (`284ddfb`) and cleared remaining info-level `shellcheck` notices (`c8ed50b`).
- **2026-12-19** — Enabled non-root read-only access, up-to-date status reporting, and consolidated subcommands / `:lib+run` syntax (`013c119`, `0643652`, `e86be70`, `3093aae`, `c1e6124`).
- **2026-12-19** — Simplified `inst` to a single `tar.gz` URL and added `uny_find_zstd` / BusyBox-safe zstd extraction (`2b1bcd0`, `f49679e`, `a9407a4`).
