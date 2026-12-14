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
    if [ -s "/uny/cache/pkg/${pkg}-${pkgver}.sha256" ] || fetch_cached_fruit "${pkg}-${pkgver}.sha256"; then
        if grep -q " ${_vcf_asset}\$" "/uny/cache/pkg/${pkg}-${pkgver}.sha256"; then
            (cd /uny/cache/pkg && grep " ${_vcf_asset}\$" "${pkg}-${pkgver}.sha256" | sha256sum -c - >/dev/null 2>&1) || {
                echo "Checksum verification failed for ${_vcf_asset}."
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

    fetch_cached_fruit "$_efa_asset" || return 1
    verify_cached_fruit "$_efa_asset" || return 1
    [ "${UNY_QUIET:-0}" != "1" ] && [ -t 1 ] && [ -n "${_dl_prefix:-}" ] && printf '\r\033[K%s: Installing...' "$_dl_prefix"

    mkdir -p "$_efa_dest"
    if [ -z "$_efa_subpath" ]; then
        tar --zstd -xf "/uny/cache/pkg/${_efa_asset}" -C "$_efa_dest"
        return $?
    fi

    _list_tmp="/tmp/.uny_tarlist_$$"
    _want_tmp="/tmp/.uny_tarwant_$$"
    tar --zstd -tf "/uny/cache/pkg/${_efa_asset}" >"$_list_tmp" || {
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
    tar --zstd -xf "/uny/cache/pkg/${_efa_asset}" -C "$_efa_dest" -T "$_want_tmp"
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

    _list_file="/tmp/.uny_cfg_$$"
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
    if [ -f "${_hook_dir}/meta/${_hook_name}.sh" ]; then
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
    UNY_PKG_NAME="$_hook_pkg" UNY_PKG_VER="$_hook_ver" UNY_PKG_DIR="$_hook_dir" \
        "$_hook_interp" "$_hook_script"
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
    if [ -x /uny/pkg/unypkg/bin/unyp ]; then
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
