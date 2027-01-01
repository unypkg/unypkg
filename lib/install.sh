#!/usr/bin/env sh
# shellcheck disable=2034,2154

# Package spec parsing, split/subpath extraction, and installation helpers.

# Parses pkgopt into:
#   pkg, pkgveropt, want_split, want_dev, want_doc, want_src, want_deps, pkg_subpath
# Supported forms:
#   openssl | openssl/latest | openssl/3.4.0-1
#   gcc:lib-gcc | gcc/16.2.0-1:lib-gcc | gcc/16.2.0-1:run
#   gcc/16.2.0-1:lib-gcc/lib/libgcc_s.so* | gcc:lib-gcc/lib/libgcc_s.so.1
#   openssl/dev | openssl/latest/dev | openssl/doc | openssl/all | openssl/complete | openssl/src
#   openssl/bin/openssl | openssl/latest/bin/openssl | openssl/3.4.0-1/bin/openssl
#   openssl/nd | openssl/nodep | openssl/dev/nd
parse_pkg_options() {
    pkg=""
    pkgveropt=""
    want_split="run"
    want_dev="${UNY_INSTALL_DEV:-no}"
    want_doc="${UNY_INSTALL_DOC:-no}"
    want_src="no"
    want_deps="yes"
    pkg_subpath=""
    _colon_subpath=""

    _raw_opt="$pkgopt"
    case "$_raw_opt" in
    *:*)
        _after_colon="${_raw_opt#*:}"
        _raw_opt="${_raw_opt%%:*}"
        case "$_after_colon" in
        */*)
            want_split="${_after_colon%%/*}"
            _colon_subpath="${_after_colon#*/}"
            ;;
        *)
            want_split="$_after_colon"
            _colon_subpath=""
            ;;
        esac
        ;;
    esac

    case "$_raw_opt" in
    */*)
        pkg="${_raw_opt%%/*}"
        _rest="${_raw_opt#*/}"
        ;;
    *)
        pkg="$_raw_opt"
        [ -n "$_colon_subpath" ] && pkg_subpath="$_colon_subpath"
        return 0
        ;;
    esac

    # Strip optional leading version / "latest" segment
    _first="${_rest%%/*}"
    _is_ver="no"
    case "$_first" in
    latest)
        pkgveropt=""
        _is_ver="yes"
        ;;
    [0-9]*)
        pkgveropt="$_first"
        _is_ver="yes"
        ;;
    esac
    if [ "$_is_ver" = "yes" ]; then
        case "$_rest" in
        */*) _rest="${_rest#*/}" ;;
        *) _rest="" ;;
        esac
    fi

    # Consume modifier tokens; first non-modifier starts pkg_subpath
    while [ -n "$_rest" ]; do
        _seg="${_rest%%/*}"
        case "$_seg" in
        dev) want_dev="yes" ;;
        doc) want_doc="yes" ;;
        src) want_src="yes" ;;
        all | complete)
            want_dev="yes"
            want_doc="yes"
            ;;
        nd | nodep) want_deps="no" ;;
        *)
            pkg_subpath="$_rest"
            break
            ;;
        esac
        case "$_rest" in
        */*) _rest="${_rest#*/}" ;;
        *) _rest="" ;;
        esac
    done
    [ -n "$_colon_subpath" ] && pkg_subpath="$_colon_subpath"
    return 0
}

verify_cached_fruit() {
    _vcf_asset="$1"
    _vcf_split="${2:-run}"
    _vcf_idx_hash="$(uny_index_asset_sha256 "$pkg" "$pkgver" "$_vcf_split" 2>/dev/null || true)"
    if [ -n "$_vcf_idx_hash" ]; then
        _vcf_got_hash="$(sha256sum "/uny/cache/pkg/${_vcf_asset}" 2>/dev/null | awk '{print $1}')"
        if [ "$_vcf_got_hash" != "$_vcf_idx_hash" ]; then
            echo "Checksum verification failed for ${_vcf_asset} (expected ${_vcf_idx_hash}, got ${_vcf_got_hash})." >&2
            rm -f "/uny/cache/pkg/${_vcf_asset}"
            return 1
        fi
        return 0
    fi
    if [ -s "/uny/cache/pkg/${pkg}-${pkgver}.sha256" ] || fetch_cached_fruit "${pkg}-${pkgver}.sha256"; then
        if grep -q " ${_vcf_asset}\$" "/uny/cache/pkg/${pkg}-${pkgver}.sha256"; then
            (cd /uny/cache/pkg && grep " ${_vcf_asset}\$" "${pkg}-${pkgver}.sha256" | sha256sum -c - >/dev/null 2>&1) || {
                echo "Checksum verification failed for ${_vcf_asset}." >&2
                rm -f "/uny/cache/pkg/${_vcf_asset}"
                return 1
            }
        fi
    fi
    return 0
}

extract_fruit_archive() {
    _efa_asset="$1"
    _efa_dest="$2"
    _efa_subpath="${3:-}"

    if [ -n "${UNY_STATE_FILE:-}" ]; then
        printf '%s: Downloading...\n' "${_dl_prefix:-${pkg}-${pkgver}}" >"${UNY_STATE_FILE}.tmp" && mv -f "${UNY_STATE_FILE}.tmp" "$UNY_STATE_FILE"
    elif [ "${UNY_QUIET:-0}" != "1" ] && [ -t 1 ] && [ "${TERM:-}" != "dumb" ] && [ -n "${_dl_prefix:-}" ]; then
        if [ -n "${UNY_TTY_MAIN_LABEL:-}" ] && [ "$_dl_prefix" != "$UNY_TTY_MAIN_LABEL" ]; then
            printf '\r\033[K%s: Installing dependencies: %s: Downloading...' "$UNY_TTY_MAIN_LABEL" "$_dl_prefix"
        else
            printf '\r\033[K%s: Downloading...' "$_dl_prefix"
        fi
    fi
    fetch_cached_fruit "$_efa_asset" || return 1
    if [ -n "${UNY_STATE_FILE:-}" ]; then
        rm -f "${UNY_STATE_FILE}.hdr"
        printf '%s: Verifying...\n' "${_dl_prefix:-${pkg}-${pkgver}}" >"${UNY_STATE_FILE}.tmp" && mv -f "${UNY_STATE_FILE}.tmp" "$UNY_STATE_FILE"
    fi
    verify_cached_fruit "$_efa_asset" "${_efa_split:-run}" || return 1
    if [ -n "${UNY_STATE_FILE:-}" ]; then
        rm -f "${UNY_STATE_FILE}.hdr"
        printf '%s: Extracting...\n' "${_dl_prefix:-${pkg}-${pkgver}}" >"${UNY_STATE_FILE}.tmp" && mv -f "${UNY_STATE_FILE}.tmp" "$UNY_STATE_FILE"
    elif [ "${UNY_QUIET:-0}" != "1" ] && [ -t 1 ] && [ "${TERM:-}" != "dumb" ] && [ -n "${_dl_prefix:-}" ]; then
        if [ -n "${UNY_TTY_MAIN_LABEL:-}" ] && [ "$_dl_prefix" != "$UNY_TTY_MAIN_LABEL" ]; then
            printf '\r\033[K%s: Installing dependencies: %s: Extracting...' "$UNY_TTY_MAIN_LABEL" "$_dl_prefix"
        else
            printf '\r\033[K%s: Extracting...' "$_dl_prefix"
        fi
    fi

    mkdir -p "$_efa_dest"
    _zstd_bin="$(uny_find_zstd)" || {
        echo "ERROR: zstd not found." >&2
        return 1
    }
    if [ -z "$_efa_subpath" ]; then
        "$_zstd_bin" -dc "/uny/cache/pkg/${_efa_asset}" | tar -x -C "$_efa_dest"
        return $?
    fi

    _list_tmp="$(mktemp /tmp/.uny_tarlist.XXXXXX)" || return 1
    _want_tmp="$(mktemp /tmp/.uny_tarwant.XXXXXX)" || {
        rm -f "$_list_tmp"
        return 1
    }
    "$_zstd_bin" -dc "/uny/cache/pkg/${_efa_asset}" | tar -t >"$_list_tmp" || {
        rm -f "$_list_tmp"
        return 1
    }
    awk -v subp="$_efa_subpath" '
        BEGIN {
            has_glob = (index(subp, "*") > 0 || index(subp, "?") > 0)
            if (has_glob) {
                re = ""
                for (i = 1; i <= length(subp); i++) {
                    c = substr(subp, i, 1)
                    if (c == "*") re = re ".*"
                    else if (c == "?") re = re "."
                    else if (index(".+^$()[]{}|\\", c) > 0) re = re "\\" c
                    else re = re c
                }
                glob_re = "^" re "$"
            }
        }
        {
            raw = $0
            if (substr(raw, length(raw), 1) == "/") next
            p = raw
            sub(/^\.\//, "", p)
            if (p == "dep" || index(p, "dep/") == 1 || p == "meta" || index(p, "meta/") == 1) {
                print raw
            } else if (has_glob && p ~ glob_re) {
                print raw
            } else if (!has_glob && (p == subp || index(p, subp "/") == 1 ||
                ((index(subp, "bin/") == 1 || subp == "bin" || index(subp, "sbin/") == 1 || subp == "sbin") &&
                 (p == "lib" || index(p, "lib/") == 1)))) {
                print raw
            }
        }
    ' "$_list_tmp" >"$_want_tmp"
    rm -f "$_list_tmp"

    if [ ! -s "$_want_tmp" ]; then
        rm -f "$_want_tmp"
        echo "Subpath '${_efa_subpath}' not found in ${_efa_asset}." >&2
        return 1
    fi
    "$_zstd_bin" -dc "/uny/cache/pkg/${_efa_asset}" | tar -x -C "$_efa_dest" -T "$_want_tmp"
    _rc=$?
    rm -f "$_want_tmp"
    return $_rc
}

extract_split_fruit() {
    _esf_pkg="$1"
    _esf_ver="$2"
    _esf_split="${3:-run}"
    _esf_url="$4"
    _esf_subpath="${5:-}"

    if [ -z "$_esf_subpath" ] && uny_split_is_installed "$_esf_pkg" "$_esf_ver" "$_esf_split"; then
        if [ "${UNY_VERBOSE:-0}" = "1" ]; then
            printf '%s%s/%s:%s: Already installed\n' "${UNY_INDENT:-}" "$_esf_pkg" "$_esf_ver" "$_esf_split"
        fi
        return 0
    fi

    _saved_pkg="$pkg"
    _saved_ver="$pkgver"
    _saved_url="$download_url"
    pkg="$_esf_pkg"
    pkgver="$_esf_ver"
    download_url="$_esf_url"

    if [ "$_esf_split" = "run" ]; then
        _esf_asset="${_esf_pkg}-${_esf_ver}.tar.zst"
        _esf_dest="/uny/pkg/${_esf_pkg}/${_esf_ver}"
    elif [ "$_esf_split" = "src" ]; then
        _esf_asset="${_esf_pkg}-src-${_esf_ver}.tar.zst"
        _esf_dest="/uny/pkg/${_esf_pkg}/${_esf_ver}/src"
    else
        _esf_asset="${_esf_pkg}-${_esf_split}-${_esf_ver}.tar.zst"
        _esf_dest="/uny/pkg/${_esf_pkg}/${_esf_ver}"
    fi

    _dl_prefix="${UNY_INDENT:-}${_esf_pkg}-${_esf_ver}:${_esf_split}"
    _efa_split="$_esf_split"
    if ! extract_fruit_archive "$_esf_asset" "$_esf_dest" "$_esf_subpath"; then
        pkg="$_saved_pkg"
        pkgver="$_saved_ver"
        download_url="$_saved_url"
        return 1
    fi

    if [ -z "$_esf_subpath" ]; then
        uny_record_installed_split "$_esf_pkg" "$_esf_ver" "$_esf_split"
    fi

    pkg="$_saved_pkg"
    pkgver="$_saved_ver"
    download_url="$_saved_url"
    return 0
}

download_and_install() {
    _dl_prefix="${UNY_INDENT:-}${pkg_release}"
    if [ "${UNY_QUIET:-0}" != "1" ]; then
        if [ -t 1 ]; then
            printf '%s: Downloading...' "$_dl_prefix"
        else
            printf '%s: Downloading and installing...\n' "$_dl_prefix"
        fi
    fi

    if [ "${pkg_source_layout:-legacy}" = "fruits" ]; then
        _pkg_dest="/uny/pkg/${pkg}/${pkgver}"
        rt_asset="${pkg}-${pkgver}.tar.zst"
        if ! extract_fruit_archive "$rt_asset" "$_pkg_dest" "${pkg_subpath:-}"; then
            [ -t 1 ] && printf '\n'
            echo "Package installation failed (${rt_asset})."
            return 1
        fi

        if [ -z "${pkg_subpath:-}" ]; then
            _installed_parts="run"
            if [ "${want_dev:-no}" = "yes" ] && fetch_cached_fruit "${pkg}-dev-${pkgver}.tar.zst"; then
                if ! extract_fruit_archive "${pkg}-dev-${pkgver}.tar.zst" "$_pkg_dest"; then
                    [ -t 1 ] && printf '\n'
                    return 1
                fi
                _installed_parts="${_installed_parts} dev"
            fi
            if [ "${want_doc:-no}" = "yes" ] && fetch_cached_fruit "${pkg}-doc-${pkgver}.tar.zst"; then
                if ! extract_fruit_archive "${pkg}-doc-${pkgver}.tar.zst" "$_pkg_dest"; then
                    [ -t 1 ] && printf '\n'
                    return 1
                fi
                _installed_parts="${_installed_parts} doc"
            fi
            if [ "${want_src:-no}" = "yes" ] && fetch_cached_fruit "${pkg}-src-${pkgver}.tar.zst"; then
                if ! extract_fruit_archive "${pkg}-src-${pkgver}.tar.zst" "${_pkg_dest}/src"; then
                    [ -t 1 ] && printf '\n'
                    return 1
                fi
                _installed_parts="${_installed_parts} src"
            fi
            mkdir -p "${_pkg_dest}/meta"
            if [ -f "${_pkg_dest}/meta/parts" ]; then
                _installed_parts="$(cat "${_pkg_dest}/meta/parts") ${_installed_parts}"
            fi
            printf '%s\n' "$_installed_parts" | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' ' | sed 's/ $/\n/' >"${_pkg_dest}/meta/parts"
        fi
        if [ "${UNY_QUIET:-0}" != "1" ] && [ -t 1 ]; then
            if [ "${UNY_VERBOSE:-0}" = "1" ]; then
                printf '\r\033[K%s: Installed\n' "$_dl_prefix"
            else
                printf '\r\033[K%s: Installed' "$_dl_prefix"
            fi
        fi
        return 0
    fi

    tmp_dir="/uny/pkg/${pkg}/.tmp-$$"
    mkdir -p "$tmp_dir"
    uny_http_get "$download_url/unypkg-$pkg.tar.xz" | tar xJ -C "$tmp_dir" 2>/dev/null
    if [ -d "$tmp_dir/$pkg/$pkgver" ]; then
        [ -t 1 ] && printf '\r\033[K%s: Installing...' "$_dl_prefix"
        mkdir -p "/uny/pkg/$pkg"
        if [ -n "${pkg_subpath:-}" ]; then
            mkdir -p "/uny/pkg/$pkg/$pkgver"
            for _part in "$pkg_subpath" dep meta; do
                if [ -e "$tmp_dir/$pkg/$pkgver/$_part" ]; then
                    mkdir -p "$(dirname "/uny/pkg/$pkg/$pkgver/$_part")"
                    cp -a "$tmp_dir/$pkg/$pkgver/$_part" "/uny/pkg/$pkg/$pkgver/$_part"
                fi
            done
        else
            mv -Tf "$tmp_dir/$pkg/$pkgver" "/uny/pkg/$pkg/$pkgver"
        fi
        rm -rf "$tmp_dir"
        if [ "${UNY_QUIET:-0}" != "1" ] && [ -t 1 ]; then
            if [ "${UNY_VERBOSE:-0}" = "1" ]; then
                printf '\r\033[K%s: Installed\n' "$_dl_prefix"
            else
                printf '\r\033[K%s: Installed' "$_dl_prefix"
            fi
        fi
    else
        rm -rf "$tmp_dir"
        [ -t 1 ] && printf '\n'
        echo "Package installation failed."
        return 1
    fi
}

uny_sync_configs() {
    _name="$1"
    _ver_rev="$2"
    _src_etc="/uny/pkg/$_name/$_ver_rev/etc"
    [ -d "$_src_etc" ] || return 0

    _dst_etc="/uny/etc/$_name"
    mkdir -p "$_dst_etc"

    _list_file="$(mktemp /tmp/.uny_cfg.XXXXXX)" || return 1
    find "$_src_etc" -type f >"$_list_file"
    while IFS= read -r _f; do
        [ -n "$_f" ] || continue
        _rel="${_f#"$_src_etc/"}"
        _dst="$_dst_etc/$_rel"
        mkdir -p "$(dirname "$_dst")"
        if [ ! -e "$_dst" ]; then
            cp -a "$_f" "$_dst"
        elif ! cmp -s "$_f" "$_dst"; then
            cp -a "$_f" "${_dst}.unynew"
            echo "Config update available: ${_dst}.unynew"
        fi
    done <"$_list_file"
    rm -f "$_list_file"
}

uny_run_pkg_hook() {
    [ "${UNY_SKIP_HOOKS:-no}" = "yes" ] && return 0
    _hook_pkg="$1"
    _hook_ver="$2"
    _hook_name="$3"
    _hook_dir="/uny/pkg/${_hook_pkg}/${_hook_ver}"
    _hook_script=""
    if [ -x "${_hook_dir}/uny/${_hook_name}.sh" ]; then
        _hook_script="${_hook_dir}/uny/${_hook_name}.sh"
    elif [ -f "${_hook_dir}/meta/${_hook_name}.sh" ]; then
        _hook_script="${_hook_dir}/meta/${_hook_name}.sh"
    elif [ -f "${_hook_dir}/.uny/${_hook_name}.sh" ]; then
        _hook_script="${_hook_dir}/.uny/${_hook_name}.sh"
    fi
    [ -n "$_hook_script" ] || return 0

    _hook_interp="sh"
    read -r _first_line <"$_hook_script" 2>/dev/null || _first_line=""
    case "$_first_line" in
        *bash*) command -v bash >/dev/null 2>&1 && _hook_interp="bash" ;;
    esac
    echo "Running ${_hook_name} hook for ${_hook_pkg}/${_hook_ver}: ${_hook_script}"
    UNY_PKG_NAME="$_hook_pkg" UNY_PKG_VER="$_hook_ver" UNY_PKG_DIR="$_hook_dir" \
        "$_hook_interp" "$_hook_script" || return $?
    echo "Finished ${_hook_name} hook for ${_hook_pkg}/${_hook_ver}."
}

# Default parallel worker count: min(nproc, 4) with /proc/cpuinfo fallback.
uny_default_jobs() {
    _dj_cores=""
    if command -v nproc >/dev/null 2>&1; then
        _dj_cores="$(nproc 2>/dev/null || true)"
    fi
    if [ -z "$_dj_cores" ] && [ -r /proc/cpuinfo ]; then
        _dj_cores="$(grep -c '^processor[[:space:]]*:' /proc/cpuinfo 2>/dev/null || true)"
    fi
    case "$_dj_cores" in
    "" | *[!0-9]* | 0) _dj_cores=4 ;;
    esac
    if [ "$_dj_cores" -gt 4 ]; then
        _dj_cores=4
    fi
    printf '%s\n' "$_dj_cores"
}

# Validate a requested jobs value as a positive integer; fall back to uny_default_jobs.
uny_validate_jobs() {
    _vj_raw="${1:-}"
    case "$_vj_raw" in
    "" | *[!0-9]* | 0) uny_default_jobs ;;
    *) printf '%s\n' "$_vj_raw" ;;
    esac
}

# Phase 2 worker: fetch, verify sha256, extract all splits for a single <pkg>/<ver>,
# and record meta/splits. Never runs pre/post-install hooks.
uny_worker_install_unit() {
    _w_pkg="$1"
    _w_ver="$2"
    _w_url="$3"
    _w_splits="$4"

    for _w_sp in $_w_splits; do
        [ -n "$_w_sp" ] || continue
        extract_split_fruit "$_w_pkg" "$_w_ver" "$_w_sp" "$_w_url" || return 1
    done
    if [ -n "${UNY_STATE_FILE:-}" ]; then
        rm -f "${UNY_STATE_FILE}.hdr"
        printf '%s-%s: Done\n' "$_w_pkg" "$_w_ver" >"${UNY_STATE_FILE}.tmp" && mv -f "${UNY_STATE_FILE}.tmp" "$UNY_STATE_FILE"
    fi
    return 0
}

# Render final installed package summary with flat indented dependency block:
#   unypkg installed (<N>):
#       <pkg>:<splits>   <ver>
#
#   Dependencies installed (<M>):
#       <dep1>:<splits> <dep2>:<splits> ... (wrapped at ~90 cols, sorted)
#
# Args: <roots_file> (<pkg>\t<ver>) <plan_file> (<pkg>\t<ver>\t<split>[\t<url>])
uny_render_installed_tree() {
    _rit_roots="$1"
    _rit_plan="$2"
    [ -s "$_rit_plan" ] || return 0

    awk -F'\t' '
        NR == FNR {
            if ($1 != "" && $2 != "") {
                key = $1 "-" $2
                if (!(key in is_root)) {
                    is_root[key] = 1
                    root_order[++n_roots] = key
                    root_pkg[key] = $1
                    root_ver[key] = $2
                }
            }
            next
        }
        {
            if ($1 == "" || $2 == "") next
            key = $1 "-" $2
            sp = ($3 != "" ? $3 : "run")
            if (!(key SUBSEP sp in seen_sp)) {
                seen_sp[key SUBSEP sp] = 1
                if (key in splits) {
                    splits[key] = splits[key] "+" sp
                } else {
                    splits[key] = sp
                    pkg_of[key] = $1
                    ver_of[key] = $2
                    if (!(key in is_root)) {
                        dep_order[++n_deps] = key
                    }
                }
            }
        }
        END {
            # Collect displayed roots
            n_shown = 0
            max_w = 0
            for (i = 1; i <= n_roots; i++) {
                rk = root_order[i]
                if (!(rk in splits)) continue
                shown[++n_shown] = rk
                lbl = root_pkg[rk] ":" splits[rk]
                if (length(lbl) > max_w) max_w = length(lbl)
            }
            if (max_w < 10) max_w = 10
            pad_w = max_w + 3

            if (n_shown > 0) {
                printf "unypkg installed (%d):\n", n_shown
                for (i = 1; i <= n_shown; i++) {
                    rk = shown[i]
                    lbl = root_pkg[rk] ":" splits[rk]
                    printf "    %-" pad_w "s%s\n", lbl, root_ver[rk]
                }
            }

            if (n_deps > 0) {
                # Build formatted dep entries and insertion-sort alphabetically
                for (i = 1; i <= n_deps; i++) {
                    dk = dep_order[i]
                    deps[i] = dk ":" splits[dk]
                }
                for (i = 2; i <= n_deps; i++) {
                    tmp = deps[i]
                    j = i - 1
                    while (j >= 1 && deps[j] > tmp) {
                        deps[j + 1] = deps[j]
                        j--
                    }
                    deps[j + 1] = tmp
                }

                if (n_shown > 0) print ""
                printf "Dependencies installed (%d):\n", n_deps
                line = "    "
                for (i = 1; i <= n_deps; i++) {
                    entry = deps[i]
                    if (line == "    ") {
                        line = line entry
                    } else if (length(line) + 1 + length(entry) <= 90) {
                        line = line " " entry
                    } else {
                        print line
                        line = "    " entry
                    }
                }
                if (line != "    ") print line
            }
        }
    ' "$_rit_roots" "$_rit_plan"
}

# Render a fixed-width progress bar (UTF-8 block chars or ASCII fallback).
uny_format_progress_bar() {
    _fpb_pct="${1:-0}"
    _fpb_width="${2:-24}"

    case "$_fpb_pct" in
    '' | *[!0-9]*) _fpb_pct=0 ;;
    esac
    if [ "$_fpb_pct" -gt 100 ]; then
        _fpb_pct=100
    fi

    case "$_fpb_width" in
    '' | *[!0-9]*) _fpb_width=24 ;;
    esac

    _fpb_filled=$((_fpb_pct * _fpb_width / 100))
    if [ "$_fpb_filled" -lt 0 ]; then
        _fpb_filled=0
    fi
    if [ "$_fpb_filled" -gt "$_fpb_width" ]; then
        _fpb_filled="$_fpb_width"
    fi
    _fpb_empty=$((_fpb_width - _fpb_filled))

    _fpb_loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
    _fpb_chf='#'
    _fpb_che='-'
    case "$_fpb_loc" in
    *UTF-8* | *utf8*)
        if [ "${TERM:-}" != "linux" ]; then
            _fpb_chf='█'
            _fpb_che='░'
        fi
        ;;
    esac

    _fpb_bar=''
    _fpb_i=0
    while [ "$_fpb_i" -lt "$_fpb_filled" ]; do
        _fpb_bar="${_fpb_bar}${_fpb_chf}"
        _fpb_i=$((_fpb_i + 1))
    done
    _fpb_i=0
    while [ "$_fpb_i" -lt "$_fpb_empty" ]; do
        _fpb_bar="${_fpb_bar}${_fpb_che}"
        _fpb_i=$((_fpb_i + 1))
    done

    printf '%s' "$_fpb_bar"
}

# Format byte count compactly for slow-download progress display.
uny_fmt_bytes_pair() {
    _fb_cur="${1:-0}"
    _fb_tot="${2:-0}"
    awk -v cur="$_fb_cur" -v tot="$_fb_tot" '
        function fmt_one(b, u) {
            if (u == "M") return sprintf("%.1f", b / 1048576)
            if (u == "K") return sprintf("%d", int(b / 1024 + 0.5))
            return sprintf("%d", int(b))
        }
        function unit_of(b) {
            if (b >= 1048576) return "M"
            if (b >= 1024) return "K"
            return "B"
        }
        BEGIN {
            if (tot + 0 > 0) {
                ut = unit_of(tot)
                uc = unit_of(cur)
                if (uc == ut) {
                    print fmt_one(cur, ut) "/" fmt_one(tot, ut) ut
                } else {
                    print fmt_one(cur, uc) uc "/" fmt_one(tot, ut) ut
                }
            } else {
                uc = unit_of(cur)
                print fmt_one(cur, uc) uc
            }
        }
    '
}

# Render live fixed-height TTY progress block for active worker pool:
#   Installing <roots>:
#   [████████████░░░░░░░░░░░░]  48% (14/36)
#       <pkg>-<ver>:<splits>   <State>   (<owner>|shared)
# Updates _wp_last_lines so the caller can clear/redraw using ANSI cursor-up.
uny_render_progress_live() {
    _rpl_workdir="$1"
    _rpl_active_map="$2"
    _rpl_main_label="$3"
    _rpl_prev_lines="${4:-0}"
    _rpl_header_title="${5:-Installing packages:}"
    _rpl_done="${6:-0}"
    _rpl_total="${7:-0}"
    _rpl_owners_file="${8:-}"
    _rpl_root_count="${9:-0}"

    case "$_rpl_prev_lines" in
    '' | *[!0-9]*) _rpl_prev_lines=0 ;;
    esac
    case "$_rpl_done" in
    '' | *[!0-9]*) _rpl_done=0 ;;
    esac
    case "$_rpl_total" in
    '' | *[!0-9]*) _rpl_total=0 ;;
    esac

    _rpl_now_epoch="$(date +%s 2>/dev/null || echo 0)"
    case "$_rpl_now_epoch" in
    '' | *[!0-9]*) _rpl_now_epoch=0 ;;
    esac
    _rpl_tab="$(printf '\t')"

    _rpl_hdr="${_rpl_header_title%:}"
    _rpl_hdr="${_rpl_hdr}:"

    _rpl_new_frame="${_rpl_workdir}/.rpl_new"
    _rpl_prev_frame="${_rpl_workdir}/.rpl_prev"
    _rpl_buf="${_rpl_workdir}/.rpl_buf"
    _rpl_rows_file="${_rpl_workdir}/.rpl_rows"
    : >"$_rpl_rows_file" 2>/dev/null || _rpl_rows_file=""

    _rpl_sum_active=0
    for _rpl_pair in $_rpl_active_map; do
        _rpl_sid="${_rpl_pair%%:*}"
        if [ -s "${_rpl_workdir}/state/${_rpl_sid}" ]; then
            read -r _rpl_line <"${_rpl_workdir}/state/${_rpl_sid}" 2>/dev/null || _rpl_line=""
            [ -n "$_rpl_line" ] || continue

            case "$_rpl_line" in
            *": "*)
                _rpl_lbl="${_rpl_line%%: *}"
                _rpl_st="${_rpl_line#*: }"
                ;;
            *)
                _rpl_lbl="$_rpl_line"
                _rpl_st=""
                ;;
            esac

            _rpl_score=0
            _rpl_disp="$_rpl_st"
            case "$_rpl_st" in
            "Downloading${_rpl_tab}"*)
                _rpl_meta="${_rpl_st#Downloading"${_rpl_tab}"}"
                _rpl_tmp_file="${_rpl_meta%%"${_rpl_tab}"*}"
                _rpl_meta="${_rpl_meta#*"${_rpl_tab}"}"
                _rpl_hdr_file="${_rpl_meta%%"${_rpl_tab}"*}"
                _rpl_start_epoch="${_rpl_meta#*"${_rpl_tab}"}"
                case "$_rpl_start_epoch" in
                '' | *[!0-9]*) _rpl_start_epoch=0 ;;
                esac

                _rpl_dl_bytes=0
                if [ -n "$_rpl_tmp_file" ] && [ -e "$_rpl_tmp_file" ]; then
                    _rpl_dl_bytes="$(ls -ln "$_rpl_tmp_file" 2>/dev/null | awk '{print $5+0}')"
                    case "$_rpl_dl_bytes" in
                    '' | *[!0-9]*) _rpl_dl_bytes=0 ;;
                    esac
                fi

                _rpl_tot_bytes=0
                if [ -n "$_rpl_hdr_file" ] && [ -r "$_rpl_hdr_file" ]; then
                    _rpl_tot_bytes="$(awk 'tolower($1)=="content-length:" { sub(/\r$/, "", $2); n=$2+0 } END { print n+0 }' "$_rpl_hdr_file" 2>/dev/null || echo 0)"
                    case "$_rpl_tot_bytes" in
                    '' | *[!0-9]*) _rpl_tot_bytes=0 ;;
                    esac
                fi

                if [ "$_rpl_tot_bytes" -gt 0 ]; then
                    _rpl_score=$((_rpl_dl_bytes * 60 / _rpl_tot_bytes))
                    [ "$_rpl_score" -gt 60 ] && _rpl_score=60
                else
                    _rpl_score=20
                fi

                _rpl_elapsed=$((_rpl_now_epoch - _rpl_start_epoch))
                if [ "$_rpl_elapsed" -ge 2 ] && [ "$_rpl_tot_bytes" -gt 0 ]; then
                    _rpl_dl_pct=$((_rpl_dl_bytes * 100 / _rpl_tot_bytes))
                    [ "$_rpl_dl_pct" -gt 100 ] && _rpl_dl_pct=100
                    _rpl_mini_bar="$(uny_format_progress_bar "$_rpl_dl_pct" 8)"
                    _rpl_sz_str="$(uny_fmt_bytes_pair "$_rpl_dl_bytes" "$_rpl_tot_bytes")"
                    _rpl_disp="$(printf '[%s] %2d%% %s' "$_rpl_mini_bar" "$_rpl_dl_pct" "$_rpl_sz_str")"
                elif [ "$_rpl_elapsed" -ge 2 ] && [ "$_rpl_dl_bytes" -gt 0 ]; then
                    _rpl_sz_str="$(uny_fmt_bytes_pair "$_rpl_dl_bytes" 0)"
                    _rpl_disp="Downloading ${_rpl_sz_str}"
                else
                    _rpl_disp="Downloading..."
                fi
                ;;
            "Downloading...")
                _rpl_score=20
                ;;
            "Verifying...")
                _rpl_score=70
                ;;
            "Extracting...")
                _rpl_score=85
                ;;
            "Done")
                _rpl_score=100
                ;;
            esac

            _rpl_sum_active=$((_rpl_sum_active + _rpl_score))
            if [ -n "$_rpl_rows_file" ]; then
                printf '%s: %s\n' "$_rpl_lbl" "$_rpl_disp" >>"$_rpl_rows_file"
            fi
        fi
    done

    if [ "$_rpl_total" -gt 0 ]; then
        if [ "$_rpl_done" -ge "$_rpl_total" ]; then
            _rpl_pct=100
        else
            _rpl_pct=$(((_rpl_done * 100 + _rpl_sum_active) / _rpl_total))
            [ "$_rpl_pct" -gt 100 ] && _rpl_pct=100
            [ "$_rpl_pct" -lt 0 ] && _rpl_pct=0
        fi
    else
        _rpl_pct=100
    fi

    _rpl_main_bar="$(uny_format_progress_bar "$_rpl_pct" 24)"
    printf '%s\n' "$_rpl_hdr" >"$_rpl_new_frame"
    printf '[%s] %3d%% (%d/%d)\n' "$_rpl_main_bar" "$_rpl_pct" "$_rpl_done" "$_rpl_total" >>"$_rpl_new_frame"

    if [ -n "$_rpl_rows_file" ] && [ -s "$_rpl_rows_file" ]; then
        awk -v ofile="$_rpl_owners_file" -v rcount="$_rpl_root_count" '
            BEGIN {
                if (ofile != "" && ofile != "/dev/null") {
                    while ((getline oline < ofile) > 0) {
                        nt = split(oline, f, "\t")
                        if (nt >= 2 && f[1] != "") {
                            own[f[1]] = f[2]
                        }
                    }
                    close(ofile)
                }
            }
            {
                pos = index($0, ": ")
                if (pos > 0) {
                    lbl[++n] = substr($0, 1, pos - 1)
                    st[n] = substr($0, pos + 2)
                } else {
                    lbl[++n] = $0
                    st[n] = ""
                }
                tag[n] = ""
                if (rcount + 0 >= 2) {
                    base = lbl[n]
                    sub(/:.*/, "", base)
                    pkg = base
                    if (match(base, /-[0-9]/)) {
                        pkg = substr(base, 1, RSTART - 1)
                    }
                    if (pkg in own) {
                        if (index(own[pkg], ",") > 0) {
                            tag[n] = "(shared)"
                        } else {
                            tag[n] = "(" own[pkg] ")"
                        }
                    }
                }
                if (length(lbl[n]) > maxw) maxw = length(lbl[n])
                if (length(st[n]) > maxs) maxs = length(st[n])
            }
            END {
                if (maxw < 10) maxw = 10
                if (maxs < 14) maxs = 14
                for (i = 1; i <= n; i++) {
                    if (st[i] != "" && tag[i] != "") {
                        printf "    %-" (maxw + 3) "s%-" (maxs + 3) "s%s\n", lbl[i], st[i], tag[i]
                    } else if (st[i] != "") {
                        printf "    %-" (maxw + 3) "s%s\n", lbl[i], st[i]
                    } else {
                        printf "    %s\n", lbl[i]
                    }
                }
            }
        ' "$_rpl_rows_file" >>"$_rpl_new_frame"
        rm -f "$_rpl_rows_file"
    fi

    # Skip redraw entirely when frame is unchanged
    if [ "$_rpl_prev_lines" -gt 0 ] && [ -f "$_rpl_prev_frame" ] && cmp -s "$_rpl_new_frame" "$_rpl_prev_frame"; then
        rm -f "$_rpl_new_frame"
        return 0
    fi

    _rpl_count="$(wc -l <"$_rpl_new_frame" | tr -d '[:space:]')"
    case "$_rpl_count" in
    "" | *[!0-9]*) _rpl_count=1 ;;
    esac

    # Build atomic frame with synchronized output and per-line \033[K overwrite
    {
        printf '\033[?2026h'
        if [ "$_rpl_prev_lines" -gt 0 ]; then
            printf '\033[%dA' "$_rpl_prev_lines"
        fi
        while IFS= read -r _rpl_out_line; do
            printf '%s\033[K\n' "$_rpl_out_line"
        done <"$_rpl_new_frame"
        if [ "$_rpl_count" -lt "$_rpl_prev_lines" ]; then
            printf '\033[J'
        fi
        printf '\033[?2026l'
    } >"$_rpl_buf"

    cat "$_rpl_buf"
    mv -f "$_rpl_new_frame" "$_rpl_prev_frame"
    rm -f "$_rpl_buf"
    _wp_last_lines="$_rpl_count"
}

# Repair dangling /uny/pkg/<pkg>/<ver>/dep/* symlinks against latest installed dep dir.
uny_repair_dep_links() {
    _rdl_pkg="$1"
    _rdl_ver="$2"
    [ -d "/uny/pkg/${_rdl_pkg}/${_rdl_ver}/dep" ] || return 0
    for _dep_link in "/uny/pkg/${_rdl_pkg}/${_rdl_ver}/dep"/*; do
        [ -L "$_dep_link" ] && [ ! -e "$_dep_link" ] || continue
        _orig_target="$(readlink "$_dep_link" 2>/dev/null || true)"
        case "$_orig_target" in
        /uny/pkg/*/*)
            _link_rel="${_orig_target#/uny/pkg/}"
            _dep_pkg="${_link_rel%%/*}"
            _actual_dep_dir="$(uny_latest_pkg_dir "$_dep_pkg" 2>/dev/null || true)"
            if [ -n "$_actual_dep_dir" ]; then
                _rel_lib="${_link_rel#*/}"
                _soname_lib="lib/$(basename "$_dep_link")"
                if [ -e "${_actual_dep_dir}/${_rel_lib}" ]; then
                    rm -f "$_dep_link"
                    ln -s "${_actual_dep_dir}/${_rel_lib}" "$_dep_link"
                elif [ -e "${_actual_dep_dir}/${_soname_lib}" ]; then
                    rm -f "$_dep_link"
                    ln -s "${_actual_dep_dir}/${_soname_lib}" "$_dep_link"
                fi
            fi
            ;;
        esac
    done
}

# Phase 2 bounded POSIX sh worker pool (no xargs -P, no bash arrays).
# Reads <id>\t<pkg>\t<ver>\t<url>\t<splits> from <units_file>.
# Buffers each worker's stdout/stderr to <workdir>/logs/<id>.log and exit code to
# <workdir>/rc/<id>, flushing logs cleanly on completion.
# Stops launching new workers on first failure and returns non-zero after reaping active workers.
uny_run_worker_pool() {
    _wp_jobs="$1"
    _wp_workdir="$2"
    _wp_units="$3"
    _wp_main_label="${4:-}"
    _wp_header_title="${5:-Installing packages:}"
    _wp_owners_file="${6:-}"
    _wp_root_count="${7:-0}"

    [ -s "$_wp_units" ] || return 0

    _wp_tty_mode="no"
    if [ -t 1 ] && [ "${TERM:-}" != "dumb" ] && [ "${UNY_VERBOSE:-0}" != "1" ] && [ "${UNY_QUIET:-0}" != "1" ]; then
        _wp_tty_mode="yes"
    fi

    if [ "$_wp_jobs" -le 1 ]; then
        while IFS='	' read -r _wp_id _wp_pkg _wp_ver _wp_url _wp_splits; do
            [ -n "$_wp_id" ] || continue
            if [ "$_wp_tty_mode" = "yes" ]; then
                UNY_TTY_MAIN_LABEL="$_wp_main_label" uny_worker_install_unit "$_wp_pkg" "$_wp_ver" "$_wp_url" "$_wp_splits" || return 1
            else
                uny_worker_install_unit "$_wp_pkg" "$_wp_ver" "$_wp_url" "$_wp_splits" || return 1
            fi
        done <"$_wp_units"
        return 0
    fi

    mkdir -p "${_wp_workdir}/logs" "${_wp_workdir}/rc" "${_wp_workdir}/state"

    _wp_active_map=""
    _wp_active_count=0
    _wp_failed=0
    _wp_interrupted=0
    _wp_done_ids=""
    _wp_done_count=0
    _wp_total_count="$(wc -l <"$_wp_units" 2>/dev/null | tr -d '[:space:]')"
    case "$_wp_total_count" in
    "" | *[!0-9]*) _wp_total_count=0 ;;
    esac
    _wp_last_lines=0

    _wp_render_tty() {
        [ "$_wp_tty_mode" = "yes" ] || return 0
        uny_render_progress_live "$_wp_workdir" "$_wp_active_map" "$_wp_main_label" "$_wp_last_lines" "$_wp_header_title" "$_wp_done_count" "$_wp_total_count" "$_wp_owners_file" "$_wp_root_count"
    }

    _wp_clear_tty() {
        if [ "$_wp_tty_mode" = "yes" ] && [ "$_wp_last_lines" -gt 0 ]; then
            printf '\033[%dA\033[J' "$_wp_last_lines"
            _wp_last_lines=0
        fi
    }

    # shellcheck disable=SC2329
    _wp_kill_active() {
        for _wp_pair in $_wp_active_map; do
            _wp_kpid="${_wp_pair#*:}"
            kill "$_wp_kpid" 2>/dev/null || true
        done
        for _wp_pair in $_wp_active_map; do
            _wp_kpid="${_wp_pair#*:}"
            wait "$_wp_kpid" 2>/dev/null || true
        done
    }

    _wp_reap_done() {
        _wp_new_map=""
        _wp_new_count=0
        for _wp_pair in $_wp_active_map; do
            _wp_rid="${_wp_pair%%:*}"
            _wp_rpid="${_wp_pair#*:}"
            if ! kill -0 "$_wp_rpid" 2>/dev/null; then
                wait "$_wp_rpid" 2>/dev/null || true
                _wp_rc=1
                if [ -f "${_wp_workdir}/rc/${_wp_rid}" ]; then
                    read -r _wp_rc <"${_wp_workdir}/rc/${_wp_rid}" 2>/dev/null || _wp_rc=1
                fi
                if [ "$_wp_rc" -ne 0 ]; then
                    _wp_clear_tty
                    if [ -s "${_wp_workdir}/logs/${_wp_rid}.log" ]; then
                        cat "${_wp_workdir}/logs/${_wp_rid}.log"
                    fi
                    _wp_failed=1
                elif [ "$_wp_tty_mode" != "yes" ] && [ -s "${_wp_workdir}/logs/${_wp_rid}.log" ]; then
                    cat "${_wp_workdir}/logs/${_wp_rid}.log"
                fi
                _wp_done_ids="${_wp_done_ids} ${_wp_rid}"
                _wp_done_count=$((_wp_done_count + 1))
            else
                _wp_new_map="${_wp_new_map:+${_wp_new_map} }${_wp_pair}"
                _wp_new_count=$((_wp_new_count + 1))
            fi
        done
        _wp_active_map="$_wp_new_map"
        _wp_active_count="$_wp_new_count"
    }

    trap '_wp_interrupted=1; _wp_failed=1; _wp_kill_active' INT TERM

    _wp_queue_file="${_wp_workdir}/queue"
    cp -f "$_wp_units" "$_wp_queue_file"

    while IFS='	' read -r _wp_id _wp_pkg _wp_ver _wp_url _wp_splits; do
        [ -n "$_wp_id" ] || continue
        if [ "$_wp_failed" -ne 0 ] || [ "$_wp_interrupted" -ne 0 ]; then
            break
        fi
        while [ "$_wp_active_count" -ge "$_wp_jobs" ]; do
            _wp_reap_done
            _wp_render_tty
            if [ "$_wp_failed" -ne 0 ] || [ "$_wp_interrupted" -ne 0 ]; then
                break
            fi
            if [ "$_wp_active_count" -ge "$_wp_jobs" ]; then
                sleep 0.1 2>/dev/null || sleep 1
            fi
        done
        if [ "$_wp_failed" -ne 0 ] || [ "$_wp_interrupted" -ne 0 ]; then
            break
        fi

        (
            _wp_sub_rc=0
            UNY_STATE_FILE="${_wp_workdir}/state/${_wp_id}" UNY_QUIET="${UNY_QUIET:-0}" \
                uny_worker_install_unit "$_wp_pkg" "$_wp_ver" "$_wp_url" "$_wp_splits" \
                >"${_wp_workdir}/logs/${_wp_id}.log" 2>&1 || _wp_sub_rc=$?
            printf '%s\n' "$_wp_sub_rc" >"${_wp_workdir}/rc/${_wp_id}"
            exit "$_wp_sub_rc"
        ) &
        _wp_child_pid=$!
        _wp_active_map="${_wp_active_map:+${_wp_active_map} }${_wp_id}:${_wp_child_pid}"
        _wp_active_count=$((_wp_active_count + 1))
        _wp_render_tty
    done <"$_wp_queue_file"

    while [ "$_wp_active_count" -gt 0 ]; do
        _wp_reap_done
        _wp_render_tty
        if [ "$_wp_active_count" -gt 0 ]; then
            sleep 0.1 2>/dev/null || sleep 1
        fi
    done

    _wp_clear_tty
    trap - INT TERM

    [ "$_wp_failed" -eq 0 ] && [ "$_wp_interrupted" -eq 0 ]
}

# Phase 3 sequential hook runner over <order_file> (<pkg>\t<ver> in bottom-up topo order).
uny_run_phase3_hooks() {
    _p3_order="$1"
    [ -s "$_p3_order" ] || return 0
    while IFS='	' read -r _p3_pkg _p3_ver; do
        [ -n "$_p3_pkg" ] && [ -n "$_p3_ver" ] || continue
        uny_repair_dep_links "$_p3_pkg" "$_p3_ver"
        uny_run_pkg_hook "$_p3_pkg" "$_p3_ver" "pre-install" || return 1
        uny_sync_configs "$_p3_pkg" "$_p3_ver" || return 1
        uny_run_pkg_hook "$_p3_pkg" "$_p3_ver" "post-install" || return 1
    done <"$_p3_order"
    return 0
}

uny_install_rootfs() {
    _rf_kind="$pkg"
    _rf_ver="${pkgveropt:-}"
    _rf_repo="${UNY_ROOT_REPO:-unypkg/root}"

    _rf_tags="$(uny_http_get "https://github.com/${_rf_repo}/tags" 2>/dev/null | grep -o "/${_rf_repo}/releases/tag/${_rf_kind}-[^\"]*" | sed "s|/${_rf_repo}/releases/tag/||" | sort -uV)"
    if [ -n "$_rf_ver" ]; then
        _rf_tag="$(printf '%s\n' "$_rf_tags" | grep "^${_rf_kind}-${_rf_ver}" | tail -n 1 | tr -d '[:space:]')"
    else
        _rf_tag="$(printf '%s\n' "$_rf_tags" | grep "^${_rf_kind}-[0-9]" | tail -n 1 | tr -d '[:space:]')"
    fi

    if [ -z "$_rf_tag" ]; then
        echo "There is no rootfs release for '${_rf_kind}'${_rf_ver:+ (${_rf_ver})} in ${_rf_repo}. Aborting." >&2
        return 1
    fi

    download_url="https://github.com/${_rf_repo}/releases/download/${_rf_tag}"
    _rf_asset="unypkg-${_rf_tag}.tar.zst"
    _rf_tar_flag="--zstd"

    if [ -t 1 ]; then
        printf '%s: Downloading...' "$_rf_tag"
    else
        printf '%s: Downloading and installing into /uny...\n' "$_rf_tag"
    fi

    if ! fetch_cached_fruit "$_rf_asset"; then
        _rf_asset="unypkg-${_rf_tag}.tar.xz"
        _rf_tar_flag="-J"
        if ! fetch_cached_fruit "$_rf_asset"; then
            [ -t 1 ] && printf '\n'
            echo "Failed to download rootfs archive for ${_rf_tag}." >&2
            return 1
        fi
    fi

    [ -t 1 ] && printf '\r\033[K%s: Installing into /uny...' "$_rf_tag"
    mkdir -p /uny /uny/ver
    for _rf_d in /uny/usr/bin /uny/uny/build /uny/uny/pkg /uny/uny/git /uny/uny/etc /uny/uny/ver /uny/uny/nux; do
        if [ -L "$_rf_d" ]; then
            rm -f "$_rf_d"
        elif [ -d "$_rf_d" ]; then
            if [ "$_rf_d" = "/uny/usr/bin" ]; then
                rm -rf /uny/usr/bin
            else
                rmdir "$_rf_d" 2>/dev/null || true
            fi
        fi
    done
    _rf_unlink=""
    tar --version 2>/dev/null | grep -q GNU && _rf_unlink="-U"
    if [ "$_rf_tar_flag" = "--zstd" ]; then
        _zstd_bin="$(uny_find_zstd)" || {
            echo "ERROR: zstd not found." >&2
            return 1
        }
        if [ -x /uny/pkg/unypkg/bin/unyp ]; then
            # shellcheck disable=SC2086
            "$_zstd_bin" -dc "/uny/cache/pkg/${_rf_asset}" | tar $_rf_unlink -x --exclude='./pkg/unypkg' --exclude='pkg/unypkg' -C /uny || {
                [ -t 1 ] && printf '\n'
                return 1
            }
        else
            # shellcheck disable=SC2086
            "$_zstd_bin" -dc "/uny/cache/pkg/${_rf_asset}" | tar $_rf_unlink -x -C /uny || {
                [ -t 1 ] && printf '\n'
                return 1
            }
        fi
    elif [ -x /uny/pkg/unypkg/bin/unyp ]; then
        # shellcheck disable=SC2086
        tar "$_rf_tar_flag" $_rf_unlink -xf "/uny/cache/pkg/${_rf_asset}" --exclude='./pkg/unypkg' --exclude='pkg/unypkg' -C /uny || {
            [ -t 1 ] && printf '\n'
            return 1
        }
    else
        # shellcheck disable=SC2086
        tar "$_rf_tar_flag" $_rf_unlink -xf "/uny/cache/pkg/${_rf_asset}" -C /uny || {
            [ -t 1 ] && printf '\n'
            return 1
        }
    fi

    printf '%s\n' "${_rf_tag#"${_rf_kind}-"}" >"/uny/ver/rootfs-${_rf_kind}"
    [ -t 1 ] && printf '\r\033[K%s: Installed into /uny\n' "$_rf_tag"
    return 0
}
