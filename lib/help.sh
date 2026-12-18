#!/usr/bin/env sh

print_help_unyp() {
    cat <<'EOF'
Usage: unyp [-v|--verbose] [-j|--jobs <N>] <command> [args...]

Options:
  -v, --verbose               Show all dependencies (including already installed)
  -j, --jobs <N>              Parallel download/extract workers (default: min(nproc, 4); overrides UNY_JOBS)

Commands:
  install, i <spec...>        Download and install packages
  system-install, si <spec>   Install packages and switch /uny/nux generation
  upgrade [pkg...]            Upgrade installed packages (preserving split parts)
  remove, rm [-f] <pkg...>    Remove installed packages
  search, s [-a] [query]      Search fresh-fruits.idx (-a includes stored-fruits.idx)
  info, show <pkg[/ver]>      Show package metadata from fruit index
  sync [snapshot]             Materialize generation from /uny/ver/manifest
  rollback, rb [gen]          Switch /uny/nux to a previous generation
  gc [keep]                   Prune old generations and unreferenced packages
  autoremove, ar              Remove superseded older package versions
  verify                      Check symlinks, shared libs, and RPATHs
  status, st                  Show active generation and available generations
  list, ls                    List installed packages
  update, u                   Refresh harvest index (/uny/cache/fresh-fruits.idx)
  update-unypkg, uu           Self-update unypkg from GitHub
  version, -V, --version      Show active unypkg branch/version

Package specs (<spec>):
  <pkg>                       Latest run package (e.g. openssl, openssl/latest)
  trunk | sapling | seedling  Install latest rootfs from unypkg/root into /uny
  <pkg>/<ver>                 Specific version (e.g. openssl/3.4.0-1)
  <pkg>[/<ver>]/dev|doc|src   Include -dev, -doc, or -src split archive
  <pkg>[/<ver>]/all|complete  Include runtime + -dev + -doc
  <pkg>[/<ver>]/<subpath>     Extract only subpath + dep/ + meta/ (e.g. openssl/bin/openssl)
  .../nd | .../nodep          Skip runtime dependency installation
EOF
}
