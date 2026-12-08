#!/usr/bin/env sh
# shellcheck disable=2034,2154

# Fruit index (harvest/fresh-fruits.idx + stored-fruits.idx) and release download helpers for unypkg.

uny_fetch_index_file() {
    idx_name="$1"
    idx_dest="$2"
    index_url="https://raw.githubusercontent.com/${UNY_TREE_REPO:-unypkg/tree}/${UNY_TREE_REF:-main}/harvest/${idx_name}"
    mkdir -p /uny/cache
    tmp_idx="${idx_dest}.tmp.$$"
    if uny_http_get "$index_url" "$tmp_idx" 2>/dev/null && [ -s "$tmp_idx" ]; then
        mv -f "$tmp_idx" "$idx_dest"
        return 0
    fi
    rm -f "$tmp_idx"
    return 1
}

uny_refresh_index() {
    if uny_fetch_index_file "fresh-fruits.idx" "/uny/cache/fresh-fruits.idx"; then
        cp -f /uny/cache/fresh-fruits.idx /uny/cache/fruits.idx
        return 0
    fi
    if uny_fetch_index_file "fruits.idx" "/uny/cache/fruits.idx"; then
        return 0
    fi
    return 1
}

uny_ensure_index() {
    ttl="${UNY_INDEX_TTL:-300}"
    if [ ! -s /uny/cache/fresh-fruits.idx ] && [ ! -s /uny/cache/fruits.idx ]; then
        uny_refresh_index || return 1
        return 0
    fi
    if [ "$ttl" -gt 0 ] 2>/dev/null; then
        now_ts="$(date +%s)"
        idx_check="/uny/cache/fresh-fruits.idx"
        [ -s "$idx_check" ] || idx_check="/uny/cache/fruits.idx"
        file_ts="$(stat -c %Y "$idx_check" 2>/dev/null || echo 0)"
        if [ $((now_ts - file_ts)) -gt "$ttl" ]; then
            uny_refresh_index || true
        fi
    fi
}

uny_lookup_index_file() {
    lookup_file="$1"
    [ -s "$lookup_file" ] || return 1
    # index stanzas are pre-sorted ascending by version; last matching V: is newest
    awk -v pkg="$pkg" -v pfx="${pkgveropt:-}" '
        BEGIN { RS=""; FS="\n" }
        {
            p=""; v=""; u=""
            for (i = 1; i <= NF; i++) {
                if (substr($i, 1, 2) == "P:") p = substr($i, 3)
                else if (substr($i, 1, 2) == "V:") v = substr($i, 3)
                else if (substr($i, 1, 2) == "U:") u = substr($i, 3)
            }
            if (p == pkg && v != "" && (pfx == "" || index(v, pfx) == 1)) {
                best_v = v; best_u = u
            }
        }
        END {
            if (best_v != "") print best_v "\t" best_u
        }
    ' "$lookup_file"
}

get_pkg_from_tree_index() {
    fresh_idx="/uny/cache/fresh-fruits.idx"
    [ -s "$fresh_idx" ] || fresh_idx="/uny/cache/fruits.idx"
    [ -s "$fresh_idx" ] || return 1
    idx_res="$(uny_lookup_index_file "$fresh_idx")" || idx_res=""
    if [ -z "$idx_res" ] && [ -n "${pkgveropt:-}" ]; then
        if [ ! -s /uny/cache/stored-fruits.idx ] || [ "${UNY_INDEX_TTL:-300}" -gt 0 ] 2>/dev/null; then
            uny_fetch_index_file "stored-fruits.idx" "/uny/cache/stored-fruits.idx" || true
        fi
        if [ -s /uny/cache/stored-fruits.idx ]; then
            idx_res="$(uny_lookup_index_file /uny/cache/stored-fruits.idx)" || idx_res=""
        fi
        if [ -z "$idx_res" ] && [ "${UNY_DEP_RESOLVE:-0}" = "1" ]; then
            pkgveropt=""
            idx_res="$(uny_lookup_index_file "$fresh_idx")" || idx_res=""
        fi
    fi
    [ -n "$idx_res" ] || return 1
    pkgver="$(printf '%s' "$idx_res" | cut -f1)"
    idx_url="$(printf '%s' "$idx_res" | cut -f2)"
    pkg_release="${pkg}-${pkgver}"
    fruits_repo="${UNY_FRUITS_REPO:-unypkg/fruits}"
    download_url="${idx_url:-https://github.com/${fruits_repo}/releases/download/${pkg_release}}"
    pkg_source_layout="fruits"
    return 0
}

get_pkg_release_version_and_download_url() {
    pkg_source_layout="legacy"
    if [ -z "${UNY_PKG_REPO:-}" ]; then
        uny_ensure_index 2>/dev/null || true
        if get_pkg_from_tree_index; then
            return 0
        fi
        # Fallback: scan centralized fruits tags page (non-API HTTPS) before legacy per-pkg repo
        fruits_repo="${UNY_FRUITS_REPO:-unypkg/fruits}"
        fruits_tags="$(uny_http_get "https://github.com/${fruits_repo}/tags" 2>/dev/null | grep -o "/${fruits_repo}/releases/tag/${pkg}-[^\"]*" | sed "s|/${fruits_repo}/releases/tag/${pkg}-||" | sort -uVr)"
        if [ -n "$fruits_tags" ]; then
            pkg_ver_match="$(echo "$fruits_tags" | grep "^${pkgveropt}" | sort -V | tail -n1 | tr -d "[:space:]")"
            if [ -n "$pkg_ver_match" ]; then
                pkgver="$pkg_ver_match"
                pkg_release="${pkg}-${pkgver}"
                download_url="https://github.com/${fruits_repo}/releases/download/${pkg_release}"
                pkg_source_layout="fruits"
                return 0
            fi
        fi
    fi

    repo_ns="${UNY_PKG_REPO:-unypkg/${pkg}}"
    tags_page=$(uny_http_get "https://github.com/${repo_ns}/tags" 2>/dev/null || true)
    git_tags="$(echo "$tags_page" | grep -o "/${repo_ns}/releases/tag/[^\"]*" | sed "s|/${repo_ns}/releases/tag/||" | sort -ur)"
    while ! echo "$tags_page" | grep -q "There aren’t any releases here" && [ -n "$git_tags" ]; do
        after_tag="$(echo "$git_tags" | tail -n1)"
        tags_page=$(uny_http_get "https://github.com/${repo_ns}/tags?after=${after_tag}" 2>/dev/null || true)
        if echo "$tags_page" | grep -q "/${repo_ns}/releases/tag/[^\"]*"; then
            git_tags="$git_tags
$(echo "$tags_page" | grep -o "/${repo_ns}/releases/tag/[^\"]*" | sed "s|/${repo_ns}/releases/tag/||" | sort -ur)"
        else
            break
        fi
    done

    pkg_version_releases="$(echo "$git_tags" | sort -uVr | grep "^$pkgveropt" | tr -d " ")"
    pkg_release="$(echo "$pkg_version_releases" | sort -V | tail -n1 | tr -d "[:space:]")"
    [ -z "$pkg_release" ] && echo "There is no release for the package $pkg with that version. Aborting." && return 1
    pkgver="$(echo "$pkg_release" | sed "s|-.*$||")"
    download_url="https://github.com/${repo_ns}/releases/download/$pkg_release"
}

fetch_cached_fruit() {
    asset_name="$1"
    cache_file="/uny/cache/pkg/${asset_name}"
    mkdir -p /uny/cache/pkg
    if [ ! -s "$cache_file" ]; then
        tmp_dl="${cache_file}.tmp.$$"
        if uny_http_get "${download_url}/${asset_name}" "$tmp_dl" 2>/dev/null && [ -s "$tmp_dl" ]; then
            mv -f "$tmp_dl" "$cache_file"
        else
            rm -f "$tmp_dl"
            return 1
        fi
    fi
    return 0
}

uny_active_index_file() {
    if [ -s /uny/cache/fresh-fruits.idx ]; then
        printf '/uny/cache/fresh-fruits.idx\n'
    elif [ -s /uny/cache/fruits.idx ]; then
        printf '/uny/cache/fruits.idx\n'
    else
        return 1
    fi
}

uny_search_index() {
    _query="$1"
    _use_stored="${2:-no}"
    uny_ensure_index 2>/dev/null || true
    _idx_file="$(uny_active_index_file)" || {
        echo "No fruit index available. Run 'unyp update' first." >&2
        return 1
    }
    if [ "$_use_stored" = "yes" ]; then
        if [ ! -s /uny/cache/stored-fruits.idx ]; then
            uny_fetch_index_file "stored-fruits.idx" "/uny/cache/stored-fruits.idx" || true
        fi
        [ -s /uny/cache/stored-fruits.idx ] && _idx_file="/uny/cache/stored-fruits.idx"
    fi

    awk -v q="$_query" '
        BEGIN { RS=""; FS="\n"; ql = tolower(q); found = 0 }
        {
            p=""; v=""; a=""; d=""
            for (i = 1; i <= NF; i++) {
                if (substr($i, 1, 2) == "P:") p = substr($i, 3)
                else if (substr($i, 1, 2) == "V:") v = substr($i, 3)
                else if (substr($i, 1, 2) == "A:") a = substr($i, 3)
                else if (substr($i, 1, 2) == "D:") d = substr($i, 3)
            }
            if (p == "" || v == "") next
            if (ql == "" || index(tolower(p), ql) > 0 || index(tolower(v), ql) > 0 || index(tolower(d), ql) > 0) {
                found++
                line = p "/" v
                if (a != "") line = line " [" a "]"
                print line
            }
        }
        END { if (found == 0) exit 1 }
    ' "$_idx_file" | while IFS= read -r _line; do
        _p="${_line%%/*}"
        if [ -d "/uny/pkg/$_p" ]; then
            _inst="$(find "/uny/pkg/$_p" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; 2>/dev/null | sort -V | tr '\n' ',' | sed 's/,$//')"
            if [ -n "$_inst" ]; then
                printf '%s (installed: %s)\n' "$_line" "$_inst"
                continue
            fi
        fi
        printf '%s\n' "$_line"
    done
}

uny_info_index() {
    _spec="$1"
    pkg="$_spec"
    pkgveropt=""
    case "$_spec" in
    */*)
        pkg="${_spec%%/*}"
        pkgveropt="${_spec#*/}"
        [ "$pkgveropt" = "latest" ] && pkgveropt=""
        ;;
    esac

    uny_ensure_index 2>/dev/null || true
    _idx_file="$(uny_active_index_file)" || {
        echo "No fruit index available. Run 'unyp update' first." >&2
        return 1
    }

    _stanza="$(awk -v pkg="$pkg" -v pfx="$pkgveropt" '
        BEGIN { RS=""; FS="\n" }
        {
            p=""; v=""
            for (i = 1; i <= NF; i++) {
                if (substr($i, 1, 2) == "P:") p = substr($i, 3)
                else if (substr($i, 1, 2) == "V:") v = substr($i, 3)
            }
            if (p == pkg && v != "" && (pfx == "" || index(v, pfx) == 1)) {
                best = $0
            }
        }
        END { if (best != "") print best }
    ' "$_idx_file")"

    if [ -z "$_stanza" ] && [ -n "$pkgveropt" ]; then
        if [ ! -s /uny/cache/stored-fruits.idx ]; then
            uny_fetch_index_file "stored-fruits.idx" "/uny/cache/stored-fruits.idx" || true
        fi
        if [ -s /uny/cache/stored-fruits.idx ]; then
            _stanza="$(awk -v pkg="$pkg" -v pfx="$pkgveropt" '
                BEGIN { RS=""; FS="\n" }
                {
                    p=""; v=""
                    for (i = 1; i <= NF; i++) {
                        if (substr($i, 1, 2) == "P:") p = substr($i, 3)
                        else if (substr($i, 1, 2) == "V:") v = substr($i, 3)
                    }
                    if (p == pkg && v != "" && (pfx == "" || index(v, pfx) == 1)) {
                        best = $0
                    }
                }
                END { if (best != "") print best }
            ' /uny/cache/stored-fruits.idx)"
        fi
    fi

    if [ -z "$_stanza" ]; then
        echo "Package not found in fruit index: $_spec" >&2
        return 1
    fi

    printf '%s\n' "$_stanza" | awk -F: '
        {
            k = $1
            v = substr($0, length(k) + 2)
            if (k == "P") print "Package:      " v
            else if (k == "V") print "Version:      " v
            else if (k == "U") print "URL:          " v
            else if (k == "A") print "Parts:        " v
            else if (k == "D") print "Runtime Deps: " v
            else if (k == "B") print "Build Deps:   " v
            else if (k == "T") print "Toolchain:    " v
            else if (k == "C") print "Commit:       " v
        }
    '
    if [ -d "/uny/pkg/$pkg" ]; then
        _inst="$(find "/uny/pkg/$pkg" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; 2>/dev/null | sort -V | tr '\n' ' ' | sed 's/ $//')"
        [ -n "$_inst" ] && printf 'Installed:    %s\n' "$_inst"
    fi
}
