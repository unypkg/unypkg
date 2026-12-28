#!/usr/bin/env sh
# shellcheck disable=2034,2154

# Core path, ELF, generation, and self-update helpers for unypkg.

uny_latest_pkg_dir() {
    [ -d "/uny/pkg/$1" ] || return 1
    _dir="$(find "/uny/pkg/$1" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -n 1)"
    [ -n "$_dir" ] || return 1
    printf '%s\n' "$_dir"
}

uny_latest_pkg_ver() {
    _dir="$(uny_latest_pkg_dir "$1")" || return 1
    basename "$_dir"
}

uny_glibc_loader_name() {
    _arch="${1:-$(uname -m)}"
    case "$_arch" in
        x86_64 | amd64) printf 'ld-linux-x86-64.so.2\n' ;;
        aarch64 | arm64) printf 'ld-linux-aarch64.so.1\n' ;;
        *)
            echo "ERROR: Unsupported architecture for glibc dynamic linker: $_arch" >&2
            return 1
            ;;
    esac
}

uny_is_glibc_soname() {
    case "$1" in
        ld-linux-x86-64.so.2 | ld-linux-aarch64.so.1 | libc.so.6 | libm.so.6 | \
            libdl.so.2 | libpthread.so.0 | librt.so.1 | libresolv.so.2 | \
            libutil.so.1 | libanl.so.1 | libmvec.so.1 | libnss_*.so.* | \
            libBrokenLocale.so.1 | libnsl.so.1 | libthread_db.so.1 | libpcprofile.so)
            return 0
            ;;
        *) return 1 ;;
    esac
}

uny_glibc_ld() {
    _ld_name="$(uny_glibc_loader_name)" || return 1
    _nux_dir="$(uny_nux_path)"
    if [ -e "${_nux_dir}/glibc/${_ld_name}" ]; then
        printf '%s\n' "${_nux_dir}/glibc/${_ld_name}"
        return 0
    fi
    _glibc_dir="$(uny_latest_pkg_dir glibc)" || return 1
    _ld_path="${_glibc_dir}/lib/${_ld_name}"
    [ -e "$_ld_path" ] && printf '%s\n' "$_ld_path"
}

uny_find_zstd() {
    if command -v zstd >/dev/null 2>&1; then
        command -v zstd
        return 0
    fi
    _z_found="$(for _z_bin in /uny/pkg/zstd/*/bin/zstd /uny/pkg/unypkg/bin/zstd; do
        [ -x "$_z_bin" ] && printf '%s\n' "$_z_bin"
    done | LC_ALL=C sort -V | tail -n 1)"
    if [ -n "$_z_found" ]; then
        printf '%s\n' "$_z_found"
        return 0
    fi
    return 1
}

uny_find_curl() {
    if command -v curl >/dev/null 2>&1; then
        command -v curl
        return 0
    fi
    for _c_bin in /uny/pkg/curl/*/bin/curl; do
        if [ -x "$_c_bin" ]; then
            printf '%s\n' "$_c_bin"
            return 0
        fi
    done
    return 1
}

uny_consolidate_sbin() {
    _pkgdir="$1"
    if [ -d "$_pkgdir/sbin" ] && [ ! -L "$_pkgdir/sbin" ]; then
        mkdir -p "$_pkgdir/bin"
        for _entry in "$_pkgdir/sbin"/*; do
            [ -e "$_entry" ] || [ -L "$_entry" ] || continue
            _base="$(basename "$_entry")"
            if [ ! -e "$_pkgdir/bin/$_base" ] && [ ! -L "$_pkgdir/bin/$_base" ]; then
                mv -f "$_entry" "$_pkgdir/bin/$_base"
            else
                rm -f "$_entry"
            fi
        done
        rmdir "$_pkgdir/sbin" 2>/dev/null || rm -rf "${_pkgdir:?}/sbin"
    fi
}

uny_is_elf() {
    _f="$1"
    [ ! -L "$_f" ] && [ -f "$_f" ] || return 1
    _magic="$(od -An -N4 -tx1 "$_f" 2>/dev/null | tr -d ' \n')"
    [ "$_magic" = "7f454c46" ]
}

uny_nux_path() {
    # Inside chroot /uny, /uny/pkg is a symlink -> /pkg; on host, /uny/pkg is a real directory
    if [ -L /uny/pkg ]; then
        printf '/nux\n'
    else
        printf '/uny/nux\n'
    fi
}

uny_atomic_switch_gen() {
    _target_gen="$1"
    if [ ! -d "/uny/ver/$_target_gen" ]; then
        echo "Generation /uny/ver/$_target_gen does not exist." >&2
        return 1
    fi
    _nux_link="$(uny_nux_path)"
    rm -f "${_nux_link}.tmp"
    ln -s "/uny/ver/${_target_gen}" "${_nux_link}.tmp"
    mv -Tf "${_nux_link}.tmp" "${_nux_link}"
}

uny_materialize_generation() {
    _gen_name="$1"
    _manifest_file="${2:-/uny/ver/manifest}"
    _local_file="${3:-/uny/ver/local}"
    _tmp_gen="/uny/ver/${_gen_name}.tmp.$$"

    rm -rf "$_tmp_gen"
    mkdir -p "$_tmp_gen/bin" "$_tmp_gen/glibc"

    _excl_file="${_tmp_gen}/.excl"
    _local_specs_file="${_tmp_gen}/.local_specs"
    _specs_file="${_tmp_gen}/.specs"
    : >"$_excl_file"
    : >"$_local_specs_file"
    : >"$_specs_file"

    if [ -f "$_local_file" ]; then
        while read -r _op _spec _rest; do
            case "$_op" in
                "" | \#*) continue ;;
                -) printf '%s\n' "${_spec#unypkg/}" >>"$_excl_file" ;;
                +)
                    _rel="${_spec#unypkg/}"
                    case "$_rel" in
                        */*)
                            _name="${_rel%%/*}"
                            _prefix="${_rel#*/}"
                            _best="$(find "/uny/pkg/$_name" -mindepth 1 -maxdepth 1 -type d -name "${_prefix}*" -exec basename {} \; 2>/dev/null | sort -V | tail -n 1)"
                            [ -n "$_best" ] && printf '%s\n' "${_name}/${_best}" >>"$_local_specs_file"
                            ;;
                        *)
                            _best="$(uny_latest_pkg_ver "$_rel" 2>/dev/null || true)"
                            [ -n "$_best" ] && printf '%s\n' "${_rel}/${_best}" >>"$_local_specs_file"
                            ;;
                    esac
                    ;;
            esac
        done <"$_local_file"
    fi

    if [ -f "$_manifest_file" ]; then
        awk '
            FILENAME == ARGV[1] {
                if ($0 != "") excl[$0] = 1
                next
            }
            /^[[:space:]]*$/ || /^[[:space:]]*#/ { next }
            {
                rel = $1
                sub(/^unypkg\//, "", rel)
                skip = 0
                for (e in excl) {
                    if (rel == e || index(rel, e "/") == 1) {
                        skip = 1
                        break
                    }
                }
                if (!skip) print rel
            }
        ' "$_excl_file" "$_manifest_file" >>"$_specs_file"
    fi

    # Append local '+' specs after manifest so local overrides win in bin/
    if [ -s "$_local_specs_file" ]; then
        cat "$_local_specs_file" >>"$_specs_file"
    fi

    _glibc_spec=""
    while IFS= read -r _rel_spec; do
        [ -n "$_rel_spec" ] || continue
        case "$_rel_spec" in
            glibc/*) _glibc_spec="$_rel_spec" ;;
        esac
        _pkg_dir="/uny/pkg/$_rel_spec"
        [ -d "$_pkg_dir/bin" ] || continue
        for _item in "$_pkg_dir/bin"/*; do
            [ -e "$_item" ] || [ -L "$_item" ] || continue
            _bname="$(basename "$_item")"
            rm -f "$_tmp_gen/bin/$_bname"
            ln -s "$_item" "$_tmp_gen/bin/$_bname"
        done
    done <"$_specs_file"

    # Populate /uny/ver/<gen>/glibc exclusively with the active glibc runtime files.
    if [ -z "$_glibc_spec" ] && [ -d /uny/pkg/glibc ]; then
        _glibc_ver="$(uny_latest_pkg_ver glibc 2>/dev/null || true)"
        [ -n "$_glibc_ver" ] && _glibc_spec="glibc/${_glibc_ver}"
    fi
    if [ -n "$_glibc_spec" ] && [ -d "/uny/pkg/${_glibc_spec}/lib" ]; then
        _glibc_lib="/uny/pkg/${_glibc_spec}/lib"
        for _gitem in "$_glibc_lib"/*; do
            [ -e "$_gitem" ] || [ -L "$_gitem" ] || continue
            _gname="$(basename "$_gitem")"
            if [ "$_gname" = "gconv" ] || uny_is_glibc_soname "$_gname"; then
                rm -f "$_tmp_gen/glibc/$_gname"
                ln -s "$_gitem" "$_tmp_gen/glibc/$_gname"
            fi
        done
    fi

    cp -f "$_specs_file" "$_tmp_gen/manifest"

    if [ ! -e "$_tmp_gen/bin/which" ] && [ -x /uny/pkg/unypkg/bin/which ]; then
        rm -f "$_tmp_gen/bin/which"
        ln -s /uny/pkg/unypkg/bin/which "$_tmp_gen/bin/which"
    fi
    if [ -x /uny/pkg/unypkg/bin/ldd ]; then
        rm -f "$_tmp_gen/bin/ldd"
        ln -s /uny/pkg/unypkg/bin/ldd "$_tmp_gen/bin/ldd"
    fi

    rm -f "$_excl_file" "$_local_specs_file" "$_specs_file"
    rm -rf "/uny/ver/${_gen_name}"
    mv -Tf "$_tmp_gen" "/uny/ver/${_gen_name}"
    uny_atomic_switch_gen "$_gen_name"
}

uny_repair_dep_links() {
    _gen_manifest="${1:-}"
    _relinked=0
    _preserved=0

    for _dlink in /uny/pkg/*/*/dep/*; do
        [ -L "$_dlink" ] || continue
        _soname="$(basename "$_dlink")"
        if uny_is_glibc_soname "$_soname"; then
            continue
        fi
        _target="$(readlink "$_dlink" 2>/dev/null || true)"
        case "$_target" in
            /uny/pkg/*/*/*) _rel="${_target#/uny/pkg/}" ;;
            /pkg/*/*/*) _rel="${_target#/pkg/}" ;;
            *) continue ;;
        esac
        _dep_pkg="${_rel%%/*}"
        _dep_rest="${_rel#*/}"
        _old_ver="${_dep_rest%%/*}"
        _subpath="${_dep_rest#*/}"
        [ -n "$_dep_pkg" ] && [ -n "$_old_ver" ] && [ -n "$_subpath" ] || continue

        _new_ver=""
        if [ -n "$_gen_manifest" ] && [ -s "$_gen_manifest" ]; then
            _new_ver="$(awk -v p="$_dep_pkg" '
                {
                    rel = $1
                    sub(/^unypkg\//, "", rel)
                    idx = index(rel, "/")
                    if (idx > 0 && substr(rel, 1, idx - 1) == p) {
                        v = substr(rel, idx + 1)
                    }
                }
                END { if (v != "") print v }
            ' "$_gen_manifest")"
        fi
        if [ -z "$_new_ver" ]; then
            _new_ver="$(uny_latest_pkg_ver "$_dep_pkg" 2>/dev/null || true)"
        fi
        [ -n "$_new_ver" ] && [ "$_new_ver" != "$_old_ver" ] || continue

        _cand="/uny/pkg/${_dep_pkg}/${_new_ver}/${_subpath}"
        if [ ! -e "$_cand" ] && [ -e "/uny/pkg/${_dep_pkg}/${_new_ver}/lib/${_soname}" ]; then
            _cand="/uny/pkg/${_dep_pkg}/${_new_ver}/lib/${_soname}"
        fi
        if [ -e "$_cand" ]; then
            rm -f "${_dlink}.tmp"
            ln -s "$_cand" "${_dlink}.tmp"
            mv -Tf "${_dlink}.tmp" "$_dlink"
            _relinked=$((_relinked + 1))
        else
            _preserved=$((_preserved + 1))
        fi
    done

    if [ "$_relinked" -gt 0 ] || [ "$_preserved" -gt 0 ]; then
        echo "dep/ maintenance: relinked=$_relinked preserved_abi_old=$_preserved"
    fi
}

uny_http_get() {
    _http_url="$1"
    _http_dest="${2:-}"
    _http_hdr="${3:-}"
    _curl_bin="$(uny_find_curl 2>/dev/null || true)"
    if [ -n "$_curl_bin" ]; then
        if [ -n "$_http_dest" ] && [ "$_http_dest" != "-" ]; then
            if [ -n "$_http_hdr" ]; then
                "$_curl_bin" -fsSL --connect-timeout 15 --max-time 300 -D "$_http_hdr" "$_http_url" -o "$_http_dest"
            else
                "$_curl_bin" -fsSL --connect-timeout 15 --max-time 300 "$_http_url" -o "$_http_dest"
            fi
        else
            "$_curl_bin" -fsSL --connect-timeout 15 --max-time 300 "$_http_url"
        fi
    elif command -v wget >/dev/null 2>&1; then
        if [ -n "$_http_dest" ] && [ "$_http_dest" != "-" ]; then
            wget -q "$_http_url" -O "$_http_dest"
        else
            wget -q "$_http_url" -O-
        fi
    else
        echo "Error: neither curl nor wget is available to download $_http_url" >&2
        return 1
    fi
}

update_unypkg() {
    echo "Updating the unypkg script."
    ref="${UNY_UNYPKG_REF:-release}"
    _base_dir="/uny/pkg/unypkg"
    mkdir -p "$_base_dir"
    _tmp_dir="${_base_dir}/.tmp-$$"
    rm -rf "$_tmp_dir"
    mkdir -p "$_tmp_dir"
    if ! uny_http_get "https://github.com/unypkg/unypkg/archive/refs/heads/${ref}.tar.gz" | tar xz -C "$_tmp_dir"; then
        rm -rf "$_tmp_dir"
        echo "Something went wrong, unypkg did not update right." >&2
        exit 1
    fi
    if [ ! -d "$_tmp_dir/unypkg-${ref}/bin" ]; then
        rm -rf "$_tmp_dir"
        echo "Something went wrong, unypkg did not update right." >&2
        exit 1
    fi

    # Check whether the downloaded files actually differ from the installed copy
    _old_sum=""
    _new_sum=""
    if [ -d "${_base_dir}/${ref}/bin" ] && [ -d "${_base_dir}/${ref}/lib" ]; then
        _old_sum="$( (cd "${_base_dir}/${ref}" && find bin lib -type f | sort | xargs sha256sum 2>/dev/null) | sha256sum | awk '{print $1}')"
        _new_sum="$( (cd "$_tmp_dir/unypkg-${ref}" && find bin lib -type f | sort | xargs sha256sum 2>/dev/null) | sha256sum | awk '{print $1}')"
    fi
    if [ -n "$_old_sum" ] && [ "$_old_sum" = "$_new_sum" ]; then
        rm -rf "$_tmp_dir"
        echo "unypkg (${ref}) is already up to date."
        return 0
    fi

    rm -rf "${_base_dir:?}/${ref:?}"
    mv -f "$_tmp_dir/unypkg-${ref}" "${_base_dir}/${ref}"
    rm -rf "$_tmp_dir"

    for _legacy in bin lib inst README.md .github; do
        if [ -d "${_base_dir}/${_legacy}" ] && [ ! -L "${_base_dir}/${_legacy}" ]; then
            rm -rf "${_base_dir:?}/${_legacy:?}"
        fi
    done
    rm -f "${_base_dir}/bin" "${_base_dir}/lib" "${_base_dir}/inst"
    ln -s "${ref}/bin" "${_base_dir}/bin"
    ln -s "${ref}/lib" "${_base_dir}/lib"
    ln -s "${ref}/inst" "${_base_dir}/inst"

    chmod +x "${_base_dir}/${ref}/bin/unyp" "${_base_dir}/${ref}/bin/unyc" "${_base_dir}/${ref}/bin/which" "${_base_dir}/${ref}/bin/ldd"
    if [ -d "${_base_dir}/${ref}/keys" ]; then
        mkdir -p /uny/etc/unypkg/keys
        for _pub in "${_base_dir}/${ref}/keys"/*.pub; do
            [ -f "$_pub" ] && cp -f "$_pub" /uny/etc/unypkg/keys/
        done
    fi
    ln -sf "${_base_dir}/bin/unyp" /bin/unyp
    ln -sf "${_base_dir}/bin/unyc" /bin/unyc
    if [ -d /uny/nux/bin ]; then
        [ ! -e /uny/nux/bin/which ] && ln -sf "${_base_dir}/bin/which" /uny/nux/bin/which
        ln -sf "${_base_dir}/bin/ldd" /uny/nux/bin/ldd
    fi
    echo "Successfully updated unypkg (${ref})."
}

_uny_has_nux_path() {
    grep -qE '(^|[^[:alnum:]_])(/uny)?/nux/bin([^[:alnum:]_]|$)' "$1" 2>/dev/null
}

_uny_append_path_posix() {
    _target="$1"
    [ -f "$_target" ] || return 0
    _uny_has_nux_path "$_target" && return 0
    cat >>"$_target" <<'EOF'

# Added by unypkg
case ":${PATH:-}:" in
    *:/uny/nux/bin:*) ;;
    *) export PATH="/uny/nux/bin${PATH:+:$PATH}" ;;
esac
EOF
}

_uny_append_path_fish() {
    _target="$1"
    [ -f "$_target" ] || return 0
    _uny_has_nux_path "$_target" && return 0
    cat >>"$_target" <<'EOF'

# Added by unypkg
if not contains /uny/nux/bin $PATH
    set -gx PATH /uny/nux/bin $PATH
end
EOF
}

_uny_append_path_csh() {
    _target="$1"
    [ -f "$_target" ] || return 0
    _uny_has_nux_path "$_target" && return 0
    cat >>"$_target" <<'EOF'

# Added by unypkg
if ( "${PATH}" !~ */uny/nux/bin* ) then
    setenv PATH "/uny/nux/bin:${PATH}"
endif
EOF
}

_uny_detect_shells() {
    _shells=""
    _add_sh() {
        _s="${1##*/}"
        [ -n "$_s" ] || return 0
        case " $_shells " in
            *" $_s "*) ;;
            *) _shells="${_shells:+$_shells }$_s" ;;
        esac
    }

    if [ -r /etc/shells ]; then
        while IFS= read -r _line; do
            case "$_line" in
                "" | \#*) continue ;;
                *) _add_sh "$_line" ;;
            esac
        done </etc/shells
    fi

    if [ -r /etc/passwd ]; then
        while IFS=: read -r _u _p _uid _gid _g _h _sh; do
            [ -n "$_sh" ] || continue
            case "$_sh" in
                */nologin | */false | */sync | */halt | */shutdown) continue ;;
                *) _add_sh "$_sh" ;;
            esac
        done </etc/passwd
    fi

    for _cand in sh bash dash ash zsh ksh mksh fish csh tcsh; do
        if command -v "$_cand" >/dev/null 2>&1; then
            _add_sh "$_cand"
        fi
    done

    printf '%s\n' "$_shells"
}

uny_configure_path() {
    _detected_shells="$(_uny_detect_shells)"

    # 1. System-wide /etc/profile.d drop-ins
    if [ -d /etc/profile.d ]; then
        if [ ! -e /etc/profile.d/unypkg.sh ]; then
            cat >/etc/profile.d/unypkg.sh <<'EOF'
# Added by unypkg
case ":${PATH:-}:" in
    *:/uny/nux/bin:*) ;;
    *) export PATH="/uny/nux/bin${PATH:+:$PATH}" ;;
esac
EOF
            chmod 644 /etc/profile.d/unypkg.sh 2>/dev/null || true
        fi
        case " $_detected_shells " in
            *" csh "* | *" tcsh "*)
                if [ ! -e /etc/profile.d/unypkg.csh ]; then
                    cat >/etc/profile.d/unypkg.csh <<'EOF'
# Added by unypkg
if ( "${PATH}" !~ */uny/nux/bin* ) then
    setenv PATH "/uny/nux/bin:${PATH}"
endif
EOF
                    chmod 644 /etc/profile.d/unypkg.csh 2>/dev/null || true
                fi
                ;;
        esac
    fi

    # 2. Fallback for /etc/profile if it does not source /etc/profile.d
    if [ -f /etc/profile ] && ! grep -q 'profile\.d' /etc/profile 2>/dev/null; then
        _uny_append_path_posix /etc/profile
    fi

    # 3. System-wide shell rc/env files
    for _rc in /etc/bash.bashrc /etc/bashrc /etc/zsh/zshenv /etc/zshenv /etc/zsh/zprofile /etc/zprofile /etc/zsh/zshrc /etc/zshrc /etc/shinit; do
        _uny_append_path_posix "$_rc"
    done

    if [ -d /etc/zsh ] && [ ! -e /etc/zsh/zshenv ] && ! _uny_has_nux_path /etc/zsh/zshrc && ! _uny_has_nux_path /etc/zsh/zprofile; then
        cat >/etc/zsh/zshenv <<'EOF'
# Added by unypkg
case ":${PATH:-}:" in
    *:/uny/nux/bin:*) ;;
    *) export PATH="/uny/nux/bin${PATH:+:$PATH}" ;;
esac
EOF
        chmod 644 /etc/zsh/zshenv 2>/dev/null || true
    fi

    if [ -d /etc/fish ] || case " $_detected_shells " in *" fish "*) true ;; *) false ;; esac then
        if [ -d /etc/fish ] || [ -d /etc/fish/conf.d ]; then
            mkdir -p /etc/fish/conf.d
            if [ ! -e /etc/fish/conf.d/unypkg.fish ]; then
                cat >/etc/fish/conf.d/unypkg.fish <<'EOF'
# Added by unypkg
if not contains /uny/nux/bin $PATH
    set -gx PATH /uny/nux/bin $PATH
end
EOF
                chmod 644 /etc/fish/conf.d/unypkg.fish 2>/dev/null || true
            fi
        fi
        _uny_append_path_fish /etc/fish/config.fish
    fi

    for _rc in /etc/csh.cshrc /etc/csh.login /etc/cshrc; do
        _uny_append_path_csh "$_rc"
    done

    # 4. PAM /etc/environment
    if [ -f /etc/environment ] && ! _uny_has_nux_path /etc/environment; then
        if grep -q '^PATH=' /etc/environment 2>/dev/null; then
            _env_tmp="/tmp/.uny_env_$$"
            awk '
                BEGIN { done = 0 }
                !done && /^PATH="/ { sub(/^PATH="/, "PATH=\"/uny/nux/bin:"); done = 1 }
                !done && /^PATH='\''/ { sub(/^PATH='\''/, "PATH='\''/uny/nux/bin:"); done = 1 }
                !done && /^PATH=[^"'\'']/ { sub(/^PATH=/, "PATH=/uny/nux/bin:"); done = 1 }
                { print }
            ' /etc/environment >"$_env_tmp" && cat "$_env_tmp" >/etc/environment
            rm -f "$_env_tmp"
        fi
    fi

    # 5. User profile/rc files discovered from /etc/passwd
    if [ -r /etc/passwd ]; then
        while IFS=: read -r _u _p _uid _gid _g _home _sh; do
            [ -n "$_home" ] && [ "$_home" != "/" ] && [ -d "$_home" ] || continue
            case "$_sh" in
                "" | */nologin | */false | */sync | */halt | */shutdown) continue ;;
            esac
            _sh_name="${_sh##*/}"
            _uny_append_path_posix "$_home/.profile"
            case "$_sh_name" in
                bash)
                    for _rc in "$_home/.bashrc" "$_home/.bash_profile" "$_home/.bash_login"; do
                        _uny_append_path_posix "$_rc"
                    done
                    ;;
                zsh)
                    for _rc in "$_home/.zshenv" "$_home/.zprofile" "$_home/.zshrc"; do
                        _uny_append_path_posix "$_rc"
                    done
                    ;;
                fish)
                    _uny_append_path_fish "$_home/.config/fish/config.fish"
                    ;;
                csh | tcsh)
                    for _rc in "$_home/.cshrc" "$_home/.tcshrc" "$_home/.login"; do
                        _uny_append_path_csh "$_rc"
                    done
                    ;;
            esac
        done </etc/passwd
    fi
}
