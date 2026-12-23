#!/usr/bin/env sh
# shellcheck disable=2034,2154

# Fruit index (harvest/fresh-fruits.idx + stored-fruits.idx) and release download helpers for unypkg.

uny_find_rsign() {
    if command -v rsign >/dev/null 2>&1; then
        command -v rsign
        return 0
    fi
    for _rs_bin in /uny/pkg/rsign2/*/bin/rsign; do
        if [ -x "$_rs_bin" ]; then
            printf '%s\n' "$_rs_bin"
            return 0
        fi
    done
    return 1
}

uny_verify_index_file() {
    _v_idx="$1"
    _v_sig="$2"
    _v_name="$3"
    _keys_dir="${UNY_KEYS_DIR:-/uny/etc/unypkg/keys}"
    _pub_cur="${_keys_dir}/current.pub"
    _pub_next="${_keys_dir}/next.pub"

    if [ ! -s "$_pub_cur" ] && [ ! -s "$_pub_next" ] && [ "${UNY_REQUIRE_SIG:-0}" != "1" ]; then
        return 0
    fi

    _rsign_bin="$(uny_find_rsign)" || {
        echo "ERROR: rsign binary not found; cannot verify index signature." >&2
        return 1
    }

    if [ ! -s "$_v_sig" ]; then
        echo "ERROR: Missing signature file for ${_v_name}." >&2
        return 1
    fi

    _sig_ok=0
    if [ -s "$_pub_cur" ] && "$_rsign_bin" verify "$_v_idx" -p "$_pub_cur" -x "$_v_sig" -q 2>/dev/null; then
        _sig_ok=1
    elif [ -s "$_pub_next" ] && "$_rsign_bin" verify "$_v_idx" -p "$_pub_next" -x "$_v_sig" -q 2>/dev/null; then
        _sig_ok=1
    fi

    if [ "$_sig_ok" -ne 1 ]; then
        echo "ERROR: Signature verification failed for ${_v_name}." >&2
        return 1
    fi

    _tc_info="$(awk '
        /^trusted comment:/ {
            ch=""; ts=""
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^channel=/) ch = substr($i, 9)
                else if ($i ~ /^ts=/) ts = substr($i, 4)
            }
            print ch "\t" ts
            exit
        }
    ' "$_v_sig")"

    _sig_channel="$(printf '%s' "$_tc_info" | cut -f1)"
    _sig_ts="$(printf '%s' "$_tc_info" | cut -f2)"
    _expected_channel="${UNY_CHANNEL:-rolling}"

    if [ "$_sig_channel" != "$_expected_channel" ]; then
        echo "ERROR: Index channel mismatch (got '${_sig_channel}', expected '${_expected_channel}')." >&2
        return 1
    fi

    case "$_sig_ts" in
    "" | *[!0-9]*)
        echo "ERROR: Invalid or missing timestamp in trusted comment for ${_v_name}." >&2
        return 1
        ;;
    esac

    _ts_file="${UNY_INDEX_TS_FILE:-/uny/ver/${_v_name}.ts}"

    if [ "${UNY_ALLOW_DOWNGRADE:-0}" != "1" ] && [ -s "$_ts_file" ]; then
        _prev_ts="$(cat "$_ts_file" 2>/dev/null || echo 0)"
        case "$_prev_ts" in
        "" | *[!0-9]*) _prev_ts=0 ;;
        esac
        if [ "$_sig_ts" -lt "$_prev_ts" ]; then
            echo "ERROR: Index rollback rejected for ${_v_name} (ts=${_sig_ts} < ${_prev_ts}). Pass --allow-downgrade to override." >&2
            return 1
        fi
    fi

    mkdir -p "$(dirname "$_ts_file")"
    printf '%s\n' "$_sig_ts" >"$_ts_file"
    return 0
}

uny_fetch_index_file() {
    idx_name="$1"
    idx_dest="$2"
    base_url="${UNY_INDEX_BASE_URL:-https://raw.githubusercontent.com/${UNY_TREE_REPO:-unypkg/tree}/${UNY_TREE_REF:-main}/harvest}"
    index_url="${base_url}/${idx_name}"
    sig_url="${index_url}.minisig"
    etag_file="${idx_dest}.etag"
    mkdir -p /uny/cache /uny/tmp
    tmp_idx="/uny/tmp/${idx_name}.tmp.$$"
    tmp_sig="/uny/tmp/${idx_name}.minisig.tmp.$$"
    tmp_hdr="/uny/tmp/${idx_name}.hdr.tmp.$$"

    _keys_dir="${UNY_KEYS_DIR:-/uny/etc/unypkg/keys}"
    _need_sig=0
    if [ -s "${_keys_dir}/current.pub" ] || [ -s "${_keys_dir}/next.pub" ] || [ "${UNY_REQUIRE_SIG:-0}" = "1" ]; then
        _need_sig=1
    fi

    _used_etag=0
    _new_etag=""
    case "$index_url" in
    http://* | https://*)
        if [ "${UNY_HTTP_NO_ETAG:-0}" != "1" ] && command -v curl >/dev/null 2>&1; then
            _used_etag=1
            _prev_etag=""
            if [ -s "$idx_dest" ] && [ -s "$etag_file" ]; then
                if [ "$_need_sig" -eq 0 ] || [ -s "${idx_dest}.minisig" ]; then
                    _prev_etag="$(cat "$etag_file" 2>/dev/null || true)"
                fi
            fi

            if [ -n "$_prev_etag" ]; then
                _http_code="$(curl -sSL --connect-timeout 15 --max-time 60 \
                    -H "If-None-Match: ${_prev_etag}" \
                    -D "$tmp_hdr" -o "$tmp_idx" -w '%{http_code}' \
                    "$index_url" 2>/dev/null || echo 000)"
            else
                _http_code="$(curl -sSL --connect-timeout 15 --max-time 60 \
                    -D "$tmp_hdr" -o "$tmp_idx" -w '%{http_code}' \
                    "$index_url" 2>/dev/null || echo 000)"
            fi

            if [ "$_http_code" = "304" ] && [ -s "$idx_dest" ]; then
                rm -f "$tmp_idx" "$tmp_sig" "$tmp_hdr"
                return 0
            fi
            if [ "$_http_code" != "200" ] || [ ! -s "$tmp_idx" ]; then
                rm -f "$tmp_idx" "$tmp_sig" "$tmp_hdr"
                return 1
            fi
            _new_etag="$(awk 'tolower($1) == "etag:" { sub(/^[^:]*:[[:space:]]*/, ""); sub(/\r$/, ""); print; exit }' "$tmp_hdr" 2>/dev/null || true)"
            rm -f "$tmp_hdr"
        fi
        ;;
    esac

    if [ "$_used_etag" -eq 0 ]; then
        if ! uny_http_get "$index_url" "$tmp_idx" 2>/dev/null || [ ! -s "$tmp_idx" ]; then
            rm -f "$tmp_idx" "$tmp_sig" "$tmp_hdr"
            return 1
        fi
    fi

    if [ "$_need_sig" -eq 1 ]; then
        if ! uny_http_get "$sig_url" "$tmp_sig" 2>/dev/null || [ ! -s "$tmp_sig" ]; then
            echo "ERROR: Failed to download ${idx_name}.minisig." >&2
            rm -f "$tmp_idx" "$tmp_sig" "$tmp_hdr"
            return 1
        fi
        if ! uny_verify_index_file "$tmp_idx" "$tmp_sig" "$idx_name"; then
            rm -f "$tmp_idx" "$tmp_sig" "$tmp_hdr"
            return 1
        fi
    fi

    chmod 0644 "$tmp_idx" 2>/dev/null || true
    mv -f "$tmp_idx" "$idx_dest"
    if [ -s "$tmp_sig" ]; then
        chmod 0644 "$tmp_sig" 2>/dev/null || true
        mv -f "$tmp_sig" "${idx_dest}.minisig"
    else
        rm -f "$tmp_sig"
    fi
    if [ -n "$_new_etag" ]; then
        printf '%s\n' "$_new_etag" >"$etag_file"
        chmod 0644 "$etag_file" 2>/dev/null || true
    fi
    return 0
}

uny_refresh_index() {
    _UNY_INDEX_CHANGED=0
    _ri_prev="/tmp/.uny_idx_prev.$$"
    rm -f "$_ri_prev"
    [ -f /uny/cache/fresh-fruits.idx ] && cp -f /uny/cache/fresh-fruits.idx "$_ri_prev"
    if uny_fetch_index_file "fresh-fruits.idx" "/uny/cache/fresh-fruits.idx"; then
        if [ ! -f "$_ri_prev" ] || ! cmp -s "$_ri_prev" /uny/cache/fresh-fruits.idx; then
            _UNY_INDEX_CHANGED=1
        fi
        rm -f "$_ri_prev"
        cp -f /uny/cache/fresh-fruits.idx /uny/cache/fruits.idx
        _UNY_INDEX_REFRESHED=1
        export _UNY_INDEX_CHANGED
        return 0
    fi
    rm -f "$_ri_prev"
    [ -f /uny/cache/fruits.idx ] && cp -f /uny/cache/fruits.idx "$_ri_prev"
    if uny_fetch_index_file "fruits.idx" "/uny/cache/fruits.idx"; then
        if [ ! -f "$_ri_prev" ] || ! cmp -s "$_ri_prev" /uny/cache/fruits.idx; then
            _UNY_INDEX_CHANGED=1
        fi
        rm -f "$_ri_prev"
        _UNY_INDEX_REFRESHED=1
        export _UNY_INDEX_CHANGED
        return 0
    fi
    rm -f "$_ri_prev"
    export _UNY_INDEX_CHANGED
    return 1
}

uny_ensure_index() {
    if [ "${_UNY_INDEX_REFRESHED:-0}" = "1" ]; then
        if [ -s /uny/cache/fresh-fruits.idx ] || [ -s /uny/cache/fruits.idx ]; then
            return 0
        fi
    fi
    if [ "${UNY_OFFLINE:-0}" = "1" ]; then
        if [ -s /uny/cache/fresh-fruits.idx ] || [ -s /uny/cache/fruits.idx ]; then
            return 0
        fi
        return 1
    fi
    if uny_refresh_index; then
        return 0
    fi
    # Fall back to cached index if offline / network error
    [ -s /uny/cache/fresh-fruits.idx ] || [ -s /uny/cache/fruits.idx ]
}

uny_split_is_installed() {
    _si_pkg="$1"
    _si_ver="$2"
    _si_split="${3:-run}"
    _si_dir="/uny/pkg/${_si_pkg}/${_si_ver}"
    [ -d "$_si_dir" ] || return 1
    if [ -s "${_si_dir}/meta/splits" ]; then
        grep -Fxq "$_si_split" "${_si_dir}/meta/splits"
        return $?
    fi
    if [ -s "${_si_dir}/meta/parts" ]; then
        tr ' ' '\n' <"${_si_dir}/meta/parts" | grep -Fxq "$_si_split"
        return $?
    fi
    [ "$_si_split" = "run" ]
}

uny_record_installed_split() {
    _ri_pkg="$1"
    _ri_ver="$2"
    _ri_split="${3:-run}"
    _ri_dir="/uny/pkg/${_ri_pkg}/${_ri_ver}/meta"
    mkdir -p "$_ri_dir"
    if [ ! -f "${_ri_dir}/splits" ] || ! grep -Fxq "$_ri_split" "${_ri_dir}/splits"; then
        printf '%s\n' "$_ri_split" >>"${_ri_dir}/splits"
    fi
    # Keep meta/parts in sync for backward compatibility
    _ri_parts="$_ri_split"
    if [ -f "${_ri_dir}/parts" ]; then
        _ri_parts="$(cat "${_ri_dir}/parts") ${_ri_split}"
    fi
    printf '%s\n' "$_ri_parts" | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' ' | sed 's/ $/\n/' >"${_ri_dir}/parts"
}

# Offline transitive closure resolver over a verified harvest index.
# Usage: uny_resolve_split_closure <idx_file> <pkg/ver:split> [...]
# Outputs tab-separated lines in dependency-first order: <pkg>\t<ver>\t<split>\t<url>
uny_resolve_split_closure() {
    _rsc_idx="$1"
    shift
    [ -s "$_rsc_idx" ] || return 1

    _rsc_stored="/uny/cache/stored-fruits.idx"
    case "$_rsc_idx" in
    /uny/cache/fresh-fruits.idx | /uny/cache/fruits.idx)
        if [ "${UNY_OFFLINE:-0}" != "1" ] && [ "${_UNY_STORED_REFRESHED:-0}" != "1" ]; then
            if uny_fetch_index_file "stored-fruits.idx" "$_rsc_stored" >/dev/null 2>&1; then
                _UNY_STORED_REFRESHED=1
            fi
        fi
        ;;
    esac

    [ $# -gt 0 ] || return 0
    _rsc_roots="$*"
    if [ -s "$_rsc_stored" ] && [ "$_rsc_idx" != "$_rsc_stored" ]; then
        set -- "$_rsc_stored" "$_rsc_idx"
    else
        set -- "$_rsc_idx"
    fi
    awk -v roots="$_rsc_roots" '
        BEGIN { RS=""; FS="\n" }
        {
            p=""; v=""; u=""; a=""; d=""; r=""
            for (i = 1; i <= NF; i++) {
                line = $i
                if (substr(line, 1, 2) == "P:") p = substr(line, 3)
                else if (substr(line, 1, 2) == "V:") v = substr(line, 3)
                else if (substr(line, 1, 2) == "U:") u = substr(line, 3)
                else if (substr(line, 1, 2) == "A:") a = substr(line, 3)
                else if (substr(line, 1, 2) == "D:") d = substr(line, 3)
                else if (substr(line, 1, 2) == "R:") r = substr(line, 3)
            }
            if (p == "" || v == "") next
            pv = p "/" v
            known[pv] = 1
            url[pv] = u
            avail[pv] = a
            latest[p] = v
            if (r != "") {
                nr = split(r, rarr, " ")
                for (j = 1; j <= nr; j++) {
                    eq = index(rarr[j], "=")
                    if (eq > 0) {
                        sp = substr(rarr[j], 1, eq - 1)
                        val = substr(rarr[j], eq + 1)
                        if (val != "" && val != "-") {
                            rdep[pv ":" sp] = val
                        } else {
                            rdep[pv ":" sp] = ""
                        }
                        has_rdep[pv ":" sp] = 1
                    }
                }
            }
            if (d != "") {
                nd = split(d, darr, " ")
                dlist = ""
                for (j = 1; j <= nd; j++) {
                    dep = darr[j]
                    sub(/^unypkg\//, "", dep)
                    if (dep == "") continue
                    if (index(dep, ":") == 0) dep = dep ":run"
                    dlist = (dlist == "" ? dep : dlist "," dep)
                }
                legacy_d[pv] = dlist
            }
        }
        function emit(node,   c, dstr, m, arr, i, dep, dpv, dsp, dp, dv, sl, orig) {
            if (visiting[node] || visited[node]) return
            orig = node
            c = index(node, ":")
            if (c == 0) {
                dpv = node; dsp = "run"
                node = dpv ":" dsp
            } else {
                dpv = substr(node, 1, c - 1)
                dsp = substr(node, c + 1)
            }
            if (!(dpv in known)) {
                # Fall back to latest known version of package if version missing
                sl = index(dpv, "/")
                if (sl > 0) {
                    dp = substr(dpv, 1, sl - 1)
                    if (dp in latest) {
                        dpv = dp "/" latest[dp]
                        node = dpv ":" dsp
                    }
                }
            }
            if (visiting[node] || visited[node]) return
            visiting[orig] = 1
            visiting[node] = 1
            if (node in has_rdep) {
                dstr = rdep[node]
            } else if (dsp == "run" && (dpv in legacy_d)) {
                dstr = legacy_d[dpv]
            } else {
                dstr = ""
            }
            if (dstr != "") {
                m = split(dstr, arr, ",")
                for (i = 1; i <= m; i++) {
                    dep = arr[i]
                    if (dep == "" || dep == "-") continue
                    sub(/^unypkg\//, "", dep)
                    if (index(dep, ":") == 0) dep = dep ":run"
                    emit(dep)
                }
            }
            visiting[node] = 0
            if (!visited[node] && (dpv in known)) {
                visited[node] = 1
                sl = index(dpv, "/")
                dp = substr(dpv, 1, sl - 1)
                dv = substr(dpv, sl + 1)
                print dp "\t" dv "\t" dsp "\t" url[dpv]
            }
        }
        END {
            nr = split(roots, root_arr, " ")
            for (k = 1; k <= nr; k++) {
                if (root_arr[k] != "") emit(root_arr[k])
            }
        }
    ' "$@"
}

uny_lookup_index_file() {
    lookup_file="$1"
    [ -s "$lookup_file" ] || return 1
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
                print v "\t" u
            }
        }
    ' "$lookup_file" | LC_ALL=C sort -V | tail -n 1
}

get_pkg_from_tree_index() {
    fresh_idx="/uny/cache/fresh-fruits.idx"
    [ -s "$fresh_idx" ] || fresh_idx="/uny/cache/fruits.idx"
    [ -s "$fresh_idx" ] || return 1
    idx_res="$(uny_lookup_index_file "$fresh_idx")" || idx_res=""
    if [ -z "$idx_res" ] && [ -n "${pkgveropt:-}" ]; then
        if [ "${UNY_OFFLINE:-0}" != "1" ] && [ "${_UNY_STORED_REFRESHED:-0}" != "1" ]; then
            if uny_fetch_index_file "stored-fruits.idx" "/uny/cache/stored-fruits.idx"; then
                _UNY_STORED_REFRESHED=1
            fi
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
        _fc_max=3
        _fc_try=1
        _fc_hdr=""
        if [ -n "${UNY_STATE_FILE:-}" ]; then
            _fc_hdr="${UNY_STATE_FILE}.hdr"
        fi
        while [ "$_fc_try" -le "$_fc_max" ]; do
            tmp_dl="$(mktemp "${cache_file}.tmp.XXXXXX")" || tmp_dl="${cache_file}.tmp.$$.${_fc_try}"
            if [ -n "${UNY_STATE_FILE:-}" ]; then
                rm -f "$_fc_hdr"
                _fc_start="$(date +%s 2>/dev/null || echo 0)"
                printf '%s: Downloading\t%s\t%s\t%s\n' "${_dl_prefix:-${pkg}-${pkgver}}" "$tmp_dl" "$_fc_hdr" "$_fc_start" >"${UNY_STATE_FILE}.tmp" && mv -f "${UNY_STATE_FILE}.tmp" "$UNY_STATE_FILE"
            fi
            if uny_http_get "${download_url}/${asset_name}" "$tmp_dl" "$_fc_hdr" 2>/dev/null && [ -s "$tmp_dl" ]; then
                mv -f "$tmp_dl" "$cache_file"
                [ -n "$_fc_hdr" ] && rm -f "$_fc_hdr"
                return 0
            fi
            rm -f "$tmp_dl"
            [ -n "$_fc_hdr" ] && rm -f "$_fc_hdr"
            if [ "$_fc_try" -lt "$_fc_max" ]; then
                sleep $((_fc_try * 2))
            fi
            _fc_try=$((_fc_try + 1))
        done
        return 1
    fi
    return 0
}

# Check if the harvest index advertises a given split in A: for pkg/ver.
uny_index_has_split() {
    _ihs_idx="$1"
    _ihs_pkg="$2"
    _ihs_ver="$3"
    _ihs_split="$4"
    [ -s "$_ihs_idx" ] || return 1
    awk -v p="$_ihs_pkg" -v v="$_ihs_ver" -v sp="$_ihs_split" '
        BEGIN { RS=""; FS="\n"; found=0 }
        {
            cp=""; cv=""; ca=""
            for (i = 1; i <= NF; i++) {
                if (substr($i, 1, 2) == "P:") cp = substr($i, 3)
                else if (substr($i, 1, 2) == "V:") cv = substr($i, 3)
                else if (substr($i, 1, 2) == "A:") ca = substr($i, 3)
            }
            if (cp == p && cv == v && index(" " ca " ", " " sp " ") > 0) {
                found = 1
                exit
            }
        }
        END { exit(found ? 0 : 1) }
    ' "$_ihs_idx"
}

# Group a dependency-first split plan (<pkg>\t<ver>\t<split>\t<url>) into:
#   1. <units_out>: <id>\t<pkg>\t<ver>\t<url>\t<split1 split2 ...>
#      (all splits of the same <pkg>/<ver> grouped into a single worker unit)
#   2. <order_out>: <pkg>\t<ver> in bottom-up topological order (deps first)
# Usage: uny_group_and_topo_plan <idx_file> <plan_file> <units_out> <order_out>
uny_group_and_topo_plan() {
    _gtp_idx="$1"
    _gtp_plan="$2"
    _gtp_units="$3"
    _gtp_order="$4"
    [ -s "$_gtp_plan" ] || {
        : >"$_gtp_units"
        : >"$_gtp_order"
        return 0
    }

    _gtp_stored="/uny/cache/stored-fruits.idx"
    if [ -s "$_gtp_stored" ] && [ "$_gtp_idx" != "$_gtp_stored" ]; then
        _gtp_idx_args_1="$_gtp_stored"
        _gtp_idx_args_2="$_gtp_idx"
    else
        _gtp_idx_args_1="$_gtp_idx"
        _gtp_idx_args_2=""
    fi

    # Build Phase 2 worker units (one per <pkg>/<ver>) preserving first-seen order
    awk -F'\t' '
        NF >= 3 && $1 != "" && $2 != "" {
            pv = $1 "/" $2
            sp = ($3 != "" ? $3 : "run")
            u = $4
            if (!(pv in seen_pv)) {
                seen_pv[pv] = 1
                n_pv++
                pv_list[n_pv] = pv
                pv_pkg[pv] = $1
                pv_ver[pv] = $2
                pv_url[pv] = u
                pv_splits[pv] = ""
            } else if (pv_url[pv] == "" && u != "") {
                pv_url[pv] = u
            }
            key = pv ":" sp
            if (!(key in seen_sp)) {
                seen_sp[key] = 1
                pv_splits[pv] = (pv_splits[pv] == "" ? sp : pv_splits[pv] " " sp)
            }
        }
        END {
            for (i = 1; i <= n_pv; i++) {
                pv = pv_list[i]
                print i "\t" pv_pkg[pv] "\t" pv_ver[pv] "\t" pv_url[pv] "\t" pv_splits[pv]
            }
        }
    ' "$_gtp_plan" >"$_gtp_units"

    # Compute bottom-up topological order of <pkg>/<ver> using index R:/D: edges
    # shellcheck disable=SC2086
    awk -v units_file="$_gtp_units" '
        BEGIN {
            FS = "\t"
            while ((getline line < units_file) > 0) {
                if (line == "") continue
                split(line, u, "\t")
                pv = u[2] "/" u[3]
                if (!(pv in target)) {
                    target[pv] = 1
                    n_t++
                    t_list[n_t] = pv
                    t_pkg[pv] = u[2]
                    t_ver[pv] = u[3]
                }
            }
            close(units_file)
            RS = ""
            FS = "\n"
        }
        {
            p = ""; v = ""; d = ""; r = ""
            for (i = 1; i <= NF; i++) {
                line = $i
                if (substr(line, 1, 2) == "P:") p = substr(line, 3)
                else if (substr(line, 1, 2) == "V:") v = substr(line, 3)
                else if (substr(line, 1, 2) == "D:") d = substr(line, 3)
                else if (substr(line, 1, 2) == "R:") r = substr(line, 3)
            }
            if (p == "" || v == "") next
            pv = p "/" v
            if (!(pv in target)) next
            if (r != "") {
                nr = split(r, rarr, " ")
                for (j = 1; j <= nr; j++) {
                    eq = index(rarr[j], "=")
                    if (eq <= 0) continue
                    val = substr(rarr[j], eq + 1)
                    if (val == "" || val == "-") continue
                    nd = split(val, darr, ",")
                    for (k = 1; k <= nd; k++) {
                        dep = darr[k]
                        sub(/^unypkg\//, "", dep)
                        c = index(dep, ":")
                        if (c > 0) dep = substr(dep, 1, c - 1)
                        if (dep != "" && dep != pv && (dep in target)) {
                            ekey = pv "|" dep
                            if (!(ekey in seen_edge)) {
                                seen_edge[ekey] = 1
                                deps[pv] = (deps[pv] == "" ? dep : deps[pv] " " dep)
                            }
                        }
                    }
                }
            } else if (d != "") {
                nd = split(d, darr, " ")
                for (j = 1; j <= nd; j++) {
                    dep = darr[j]
                    sub(/^unypkg\//, "", dep)
                    c = index(dep, ":")
                    if (c > 0) dep = substr(dep, 1, c - 1)
                    if (dep != "" && dep != pv && (dep in target)) {
                        ekey = pv "|" dep
                        if (!(ekey in seen_edge)) {
                            seen_edge[ekey] = 1
                            deps[pv] = (deps[pv] == "" ? dep : deps[pv] " " dep)
                        }
                    }
                }
            }
        }
        function visit(node,   nd, arr, i) {
            if (visited[node] || visiting[node]) return
            visiting[node] = 1
            if (deps[node] != "") {
                nd = split(deps[node], arr, " ")
                for (i = 1; i <= nd; i++) {
                    if (arr[i] != "") visit(arr[i])
                }
            }
            visiting[node] = 0
            visited[node] = 1
            print t_pkg[node] "\t" t_ver[node]
        }
        END {
            for (i = 1; i <= n_t; i++) {
                visit(t_list[i])
            }
        }
    ' "$_gtp_idx_args_1" ${_gtp_idx_args_2:+"$_gtp_idx_args_2"} >"$_gtp_order"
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
        if [ "${UNY_OFFLINE:-0}" != "1" ] && [ "${_UNY_STORED_REFRESHED:-0}" != "1" ]; then
            if uny_fetch_index_file "stored-fruits.idx" "/uny/cache/stored-fruits.idx"; then
                _UNY_STORED_REFRESHED=1
            fi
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

    _match_ver="$(uny_lookup_index_file "$_idx_file" | cut -f1)"
    _stanza=""
    if [ -n "$_match_ver" ]; then
        _stanza="$(awk -v pkg="$pkg" -v ver="$_match_ver" '
            BEGIN { RS=""; FS="\n" }
            {
                p=""; v=""
                for (i = 1; i <= NF; i++) {
                    if (substr($i, 1, 2) == "P:") p = substr($i, 3)
                    else if (substr($i, 1, 2) == "V:") v = substr($i, 3)
                }
                if (p == pkg && v == ver) { print $0; exit }
            }
        ' "$_idx_file")"
    fi

    if [ -z "$_stanza" ] && [ -n "$pkgveropt" ]; then
        if [ "${UNY_OFFLINE:-0}" != "1" ] && [ "${_UNY_STORED_REFRESHED:-0}" != "1" ]; then
            if uny_fetch_index_file "stored-fruits.idx" "/uny/cache/stored-fruits.idx"; then
                _UNY_STORED_REFRESHED=1
            fi
        fi
        if [ -s /uny/cache/stored-fruits.idx ]; then
            _match_ver="$(uny_lookup_index_file /uny/cache/stored-fruits.idx | cut -f1)"
            if [ -n "$_match_ver" ]; then
                _stanza="$(awk -v pkg="$pkg" -v ver="$_match_ver" '
                    BEGIN { RS=""; FS="\n" }
                    {
                        p=""; v=""
                        for (i = 1; i <= NF; i++) {
                            if (substr($i, 1, 2) == "P:") p = substr($i, 3)
                            else if (substr($i, 1, 2) == "V:") v = substr($i, 3)
                        }
                        if (p == pkg && v == ver) { print $0; exit }
                    }
                ' /uny/cache/stored-fruits.idx)"
            fi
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
            else if (k == "R") print "Split Deps:   " v
            else if (k == "B") print "Build Deps:   " v
            else if (k == "T") print "Toolchain:    " v
            else if (k == "C") print "Commit:       " v
            else if (k == "t") print "Built (UTC):  " v
            else if (k == "Z") print "Sizes:        " v
        }
    '
    if [ -d "/uny/pkg/$pkg" ]; then
        _inst="$(find "/uny/pkg/$pkg" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; 2>/dev/null | sort -V | tr '\n' ' ' | sed 's/ $//')"
        [ -n "$_inst" ] && printf 'Installed:    %s\n' "$_inst"
    fi
}
