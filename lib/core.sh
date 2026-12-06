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

uny_glibc_ld() {
    _glibc_dir="$(uny_latest_pkg_dir glibc)" || return 1
    _ld_path="${_glibc_dir}/lib/ld-linux-x86-64.so.2"
    [ -e "$_ld_path" ] && printf '%s\n' "$_ld_path"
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
        rmdir "$_pkgdir/sbin" 2>/dev/null || rm -rf "$_pkgdir/sbin"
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
    ln -sfn "/uny/ver/${_target_gen}" "${_nux_link}.tmp"
    mv -Tf "${_nux_link}.tmp" "${_nux_link}"
}

uny_materialize_generation() {
    _gen_name="$1"
    _manifest_file="${2:-/uny/ver/manifest}"
    _local_file="${3:-/uny/ver/local}"
    _tmp_gen="/uny/ver/${_gen_name}.tmp.$$"

    rm -rf "$_tmp_gen"
    mkdir -p "$_tmp_gen/bin"

    _excl_file="${_tmp_gen}/.excl"
    _specs_file="${_tmp_gen}/.specs"
    : >"$_excl_file"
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
                    [ -n "$_best" ] && printf '%s\n' "${_name}/${_best}" >>"$_specs_file"
                    ;;
                *)
                    _best="$(uny_latest_pkg_ver "$_rel" 2>/dev/null || true)"
                    [ -n "$_best" ] && printf '%s\n' "${_rel}/${_best}" >>"$_specs_file"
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

    while IFS= read -r _rel_spec; do
        [ -n "$_rel_spec" ] || continue
        _pkg_dir="/uny/pkg/$_rel_spec"
        [ -d "$_pkg_dir/bin" ] || continue
        for _item in "$_pkg_dir/bin"/*; do
            [ -e "$_item" ] || [ -L "$_item" ] || continue
            _bname="$(basename "$_item")"
            ln -sfn "$_item" "$_tmp_gen/bin/$_bname"
        done
    done <"$_specs_file"

    rm -f "$_excl_file" "$_specs_file"
    rm -rf "/uny/ver/${_gen_name}"
    mv -Tf "$_tmp_gen" "/uny/ver/${_gen_name}"
    uny_atomic_switch_gen "$_gen_name"
}

uny_http_get() {
    _http_url="$1"
    _http_dest="${2:-}"
    if command -v wget >/dev/null 2>&1; then
        if [ -n "$_http_dest" ] && [ "$_http_dest" != "-" ]; then
            wget -q "$_http_url" -O "$_http_dest"
        else
            wget -q "$_http_url" -O-
        fi
    elif command -v curl >/dev/null 2>&1; then
        if [ -n "$_http_dest" ] && [ "$_http_dest" != "-" ]; then
            curl -fsSL "$_http_url" -o "$_http_dest"
        else
            curl -fsSL "$_http_url"
        fi
    else
        echo "Error: neither wget nor curl is available to download $_http_url" >&2
        return 1
    fi
}

update_unypkg() {
    echo "Updating the unypkg script."
    ref="${UNY_UNYPKG_REF:-release}"
    cd "$unypkg_install_dir" || exit 1
    uny_http_get "https://github.com/unypkg/unypkg/archive/refs/heads/${ref}.tar.gz" | tar xz
    update_success="$?"
    cp -a "unypkg-${ref}"/* .
    rm -rf "unypkg-${ref}"
    chmod +x "$unypkg_install_dir"/bin/unyp "$unypkg_install_dir"/bin/unyc
    ln -sf "$unypkg_install_dir"/bin/unyp /bin/unyp
    ln -sf "$unypkg_install_dir"/bin/unyc /bin/unyc
    if [ "$update_success" = 0 ]; then
        echo "Successfully updated unypkg."
    else
        echo "Something went wrong, unypkg did not update right."
        exit 1
    fi
}
