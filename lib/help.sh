#!/usr/bin/env sh

print_help_unyp() {
    cat <<'EOF'
Usage: unyp [-v|--verbose] [-j|--jobs <N>] <command> [args...]

Options:
  -v, --verbose               Show all dependencies (including already installed)
  -j, --jobs <N>              Parallel download/extract workers (default: min(nproc, 4); overrides UNY_JOBS)
  -V, --version               Show active unypkg branch/version

Commands:
  install, i <spec...>        Download, install packages, and switch /uny/nux generation
  update, u [pkg...]          Self-update unypkg, refresh index, and upgrade packages
  refresh, ref                Refresh package indexes (fresh-fruits.idx & stored-fruits.idx)
  remove, rm [-f] <pkg...>    Remove installed packages
  search, s, se [-a] [query]  Search packages (auto-refreshes index unless --offline)
  info, show <pkg[/ver]>      Show package metadata from fruit index
  repo {list|add|rm} [...]    Manage configured repositories (/etc/unyp/repos.d/*.conf)
  sync [snapshot]             Materialize generation from /uny/ver/manifest
  rollback, rb [gen]          Switch /uny/nux to a previous generation
  clean [keep]                Prune old generations, superseded versions, and unreferenced packages
  verify                      Check symlinks, shared libs, and RPATHs
  status, st                  Show active generation and available generations
  list, ls                    List installed packages

Package specs (<spec>):
  <pkg>                       Latest run package (e.g. openssl, openssl/latest)
  trunk | sapling | seedling  Install latest rootfs from unypkg/root into /uny
  <pkg>/<ver>                 Specific version (e.g. openssl/3.4.0-1)
  <pkg>[/<ver>]:<splits>      Specific split(s) joined with '+' (e.g. php:lib+run)
  <pkg>[/<ver>]/dev|doc|src   Include -dev, -doc, or -src split archive
  <pkg>[/<ver>]/all|complete  Include runtime + -dev + -doc
  <pkg>[/<ver>]/<subpath>     Extract only subpath + dep/ + meta/ (e.g. openssl/bin/openssl)
  .../nd | .../nodep          Skip runtime dependency installation
EOF
}
