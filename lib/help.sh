#!/usr/bin/env sh

print_help_unyp() {
    cat <<'EOF'
Usage: unyp [-v|--verbose] <command> [args...]

Options:
  -v, --verbose               Show all dependencies (including already installed)

Commands:
  install, i <spec...>        Download and install packages
  system-install, si <spec>   Install packages and switch /uny/nux generation
  sync | upgrade [snapshot]   Materialize generation from /uny/ver/manifest
  rollback, rb [gen]          Switch /uny/nux to a previous generation
  gc [keep]                   Prune old generations and unreferenced packages
  verify                      Check symlinks, shared libs, and RPATHs
  status, st                  Show active generation and available generations
  list, ls                    List installed packages
  update, u                   Refresh harvest index (/uny/cache/fruits.idx)
  update-unypkg, uu           Self-update unypkg from GitHub

Package specs (<spec>):
  <pkg>                       Latest runtime package (e.g. openssl, openssl/latest)
  <pkg>/<ver>                 Specific version (e.g. openssl/3.4.0-1)
  <pkg>[/<ver>]/dev|doc|src   Include -dev, -doc, or -src split archive
  <pkg>[/<ver>]/all|complete  Include runtime + -dev + -doc
  <pkg>[/<ver>]/<subpath>     Extract only subpath + dep/ + meta/ (e.g. openssl/bin/openssl)
  .../nd | .../nodep          Skip runtime dependency installation
EOF
}
