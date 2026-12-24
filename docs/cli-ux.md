# CLI & Terminal UX — unypkg/unypkg

## Output Philosophy
- Compact, aligned, low-noise output tailored for both humans and automated logs.
- Every ANSI redraw sequence is guarded so non-TTY/CI logs stay plain and readable.

## Live TTY Progress Renderer (`uny_render_progress_live` in `lib/install.sh`)

Header + fixed-height active-worker block:

```text
Installing mariadb, python:
[████████████░░░░░░░░░░░░]  48% (14/36)
    mariadb-12.3.4-12:run   Downloading...   
    glibc-2.44-7:lib        Extracting...    (shared)
    liburing-2.15-8:lib     Verifying...     (mariadb)
```

- **Progress bar (`uny_format_progress_bar`):** Fixed 24-char bar; UTF-8 blocks (`█`/`░`) when locale is UTF-8 and `TERM != linux`, otherwise ASCII (`#`/`-`).
- **Phase weighting (0–100 per active unit):**
  - `Downloading`: `0–60` scaled by bytes/Content-Length (or `20` when total size is unknown).
  - `Verifying...`: `70`.
  - `Extracting...`: `85`.
  - `Done`: `100` (counted in `<done>/<total>`).
- **Slow-download expansion:** After `>= 2s` elapsed, displays an 8-char mini-bar + percentage + compact byte pair via `uny_fmt_bytes_pair` (e.g., `[####----] 50% 500/1000B`), or `Downloading <bytes>` when `Content-Length` is unknown.
- **Multi-owner tags:** When installing `>= 2` root specs, each dependency row is tagged `(<root>)` for a single owner or `(shared)` for multiple owners.
- **Flicker-free redraws:**
  - Compares new frame against previous frame with `cmp -s`; skips redraw entirely when unchanged.
  - Wraps updates in synchronized output (`\033[?2026h` ... `\033[?2026l`), moves cursor up with `\033[<N>A`, clears each line with `\033[K`, and clears leftover lines with `\033[J` when shrinking.

## Post-Install & Upgrade Summaries

- **Install summary (`uny_render_installed_tree`):** Plain text (no ANSI), listing aligned root packages and splits, followed by an alphabetically sorted, ~90-column-wrapped flat dependency block:
  ```text
  unypkg installed (2):
      mainpkg:run+lib   1.2.3-1
      mainpkg2:run      2.3.4-2

  Dependencies installed (2):
      dep1-1.2.3-1:lib dep2-1.2.3-1:lib
  ```
- **Upgrade summary (`unyp_upgrade`):** Prints `unypkg upgraded (<N>):` with aligned `<pkg>:<splits>   <old> -> <new>` rows.
- **Already installed:** When all requested splits are already present on a TTY (and not `-v`/`--quiet`), prints `<label>: Already installed`.
- **Verbose mode (`-v` / `--verbose`):** Shows already-installed dependencies individually.

## Non-TTY / Dumb Terminal Fallback
- Under `LC_ALL=C` or `TERM=dumb`, ASCII bar characters (`#`/`-`) are used automatically.
- `uny_render_installed_tree` emits zero ANSI escape codes.
