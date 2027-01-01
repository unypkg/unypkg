#!/usr/bin/env sh
# shellcheck disable=2034,2154

# Multi-repo configuration (/etc/unyp/repos.d/*.conf), secure Bearer token
# handling via curl --config -, ETag/Range HTTP helpers, and file:// support.

uny_repos_dir() {
    printf '%s\n' "${UNY_REPOS_DIR:-/etc/unyp/repos.d}"
}

uny_repos_cache_dir() {
    printf '%s\n' "${UNY_REPOS_CACHE_DIR:-/var/cache/unyp/repos}"
}

uny_repo_tokens_dir() {
    printf '%s\n' "${UNY_REPO_TOKENS_DIR:-/etc/unyp/tokens}"
}

uny_repo_keys_dir() {
    printf '%s\n' "${UNY_REPO_KEYS_DIR:-/etc/unyp/keys}"
}

uny_repo_has_confs() {
    _rhc_dir="$(uny_repos_dir)"
    [ -d "$_rhc_dir" ] || return 1
    for _rhc_f in "$_rhc_dir"/*.conf; do
        [ -f "$_rhc_f" ] && return 0
    done
    return 1
}

# Read and validate a Bearer token file.
# Enforces owner-only permissions (0400 or 0600), strips trailing CR/LF,
# and rejects empty tokens or tokens containing whitespace, quotes, or backslashes.
# Prints the validated token to stdout; never logs or echoes the token on error.
uny_read_token_file() {
    _rtf_file="$1"
    _rtf_repo="${2:-unknown}"

    if [ ! -f "$_rtf_file" ] || [ ! -r "$_rtf_file" ]; then
        echo "ERROR: Repo '${_rtf_repo}': token_file '${_rtf_file}' does not exist or is not readable." >&2
        return 1
    fi

    _rtf_mode=""
    if command -v stat >/dev/null 2>&1; then
        _rtf_mode="$(stat -c '%a' "$_rtf_file" 2>/dev/null || stat -f '%Lp' "$_rtf_file" 2>/dev/null || true)"
    fi
    case "$_rtf_mode" in
        400 | 0400 | 600 | 0600) ;;
        "")
            echo "ERROR: Repo '${_rtf_repo}': could not inspect permissions of token_file '${_rtf_file}'." >&2
            return 1
            ;;
        *)
            echo "ERROR: Repo '${_rtf_repo}': insecure permissions (${_rtf_mode}) on token_file '${_rtf_file}'. Run: chmod 0600 '${_rtf_file}'" >&2
            return 1
            ;;
    esac

    _rtf_raw="$(cat "$_rtf_file" 2>/dev/null || true)"
    # Strip trailing CR/LF without touching internal characters.
    _rtf_tok="$(printf '%s' "$_rtf_raw" | awk '{ lines[NR] = $0 } END {
        last = NR
        while (last > 0 && lines[last] ~ /^\r*$/) last--
        for (i = 1; i <= last; i++) {
            s = lines[i]
            if (i == last) sub(/\r+$/, "", s)
            if (i > 1) printf "\n"
            printf "%s", s
        }
    }')"

    if [ -z "$_rtf_tok" ]; then
        echo "ERROR: Repo '${_rtf_repo}': token_file '${_rtf_file}' is empty." >&2
        return 1
    fi

    case "$_rtf_tok" in
        *' '* | *'	'* | *'
'* | *'"'* | *'\'*)
            echo "ERROR: Repo '${_rtf_repo}': token_file '${_rtf_file}' contains invalid characters (whitespace, quote, or backslash)." >&2
            return 1
            ;;
    esac

    printf '%s' "$_rtf_tok"
}

# Reusable HTTP/file fetch helper.
# Sets _UNY_LAST_HTTP_CODE (for HTTP/HTTPS).
# Usage:
#   uny_repo_fetch <url> <dest> [hdr_out] [token_file] [repo_name] [etag_in] [allow_resume]
# Returns:
#   0 on success (200/206/304 or file:// copy; check _UNY_LAST_HTTP_CODE for 304)
#   1 on failure (including 401/404/network/token validation error)
uny_repo_fetch() {
    _rf_url="$1"
    _rf_dest="$2"
    _rf_hdr="${3:-}"
    _rf_token_file="${4:-}"
    _rf_repo="${5:-default}"
    _rf_etag_in="${6:-}"
    _rf_resume="${7:-0}"
    _UNY_LAST_HTTP_CODE=""

    case "$_rf_url" in
        file://*)
            _rf_path="${_rf_url#file://}"
            if [ ! -f "$_rf_path" ] || [ ! -r "$_rf_path" ]; then
                echo "ERROR: Repo '${_rf_repo}': local file not found: ${_rf_path}" >&2
                return 1
            fi
            cp -f "$_rf_path" "$_rf_dest" || return 1
            _UNY_LAST_HTTP_CODE="200"
            return 0
            ;;
    esac

    _rf_tok=""
    if [ -n "$_rf_token_file" ]; then
        _rf_tok="$(uny_read_token_file "$_rf_token_file" "$_rf_repo")" || return 1
    fi

    _rf_curl="$(uny_find_curl 2>/dev/null || true)"
    if [ -z "$_rf_curl" ]; then
        if [ -n "$_rf_tok" ]; then
            echo "ERROR: Repo '${_rf_repo}': curl is required for authenticated downloads (never falling back to wget)." >&2
            return 1
        fi
        if command -v wget >/dev/null 2>&1; then
            if wget -q "$_rf_url" -O "$_rf_dest"; then
                _UNY_LAST_HTTP_CODE="200"
                return 0
            fi
            return 1
        fi
        echo "ERROR: neither curl nor wget is available to download ${_rf_url}" >&2
        return 1
    fi

    _rf_attempt=1
    while [ "$_rf_attempt" -le 2 ]; do
        _rf_code_file="${_rf_dest}.httpcode.$$"
        rm -f "$_rf_code_file"

        # Build curl config via stdin so Bearer token never appears in argv / ps / /proc/<pid>/cmdline.
        {
            printf 'url = "%s"\n' "$_rf_url"
            printf 'output = "%s"\n' "$_rf_dest"
            printf 'silent\n'
            printf 'show-error\n'
            printf 'location\n'
            printf 'connect-timeout = 15\n'
            printf 'max-time = 300\n'
            if [ -n "$_rf_hdr" ]; then
                printf 'dump-header = "%s"\n' "$_rf_hdr"
            fi
            if [ -n "$_rf_tok" ]; then
                printf 'header = "Authorization: Bearer %s"\n' "$_rf_tok"
            fi
            if [ -n "$_rf_etag_in" ]; then
                _rf_etag_esc="$(printf '%s' "$_rf_etag_in" | sed 's/\\/\\\\/g; s/"/\\"/g')"
                printf 'header = "If-None-Match: %s"\n' "$_rf_etag_esc"
            fi
            if [ "$_rf_resume" = "1" ] && [ -s "$_rf_dest" ]; then
                printf 'continue-at = -\n'
            fi
            printf 'write-out = "%%{http_code}"\n'
        } | "$_rf_curl" --config - >"$_rf_code_file" 2>/dev/null || true

        _UNY_LAST_HTTP_CODE="$(tr -d '[:space:]' <"$_rf_code_file" 2>/dev/null || true)"
        rm -f "$_rf_code_file"
        case "$_UNY_LAST_HTTP_CODE" in
            200 | 206 | 304)
                return 0
                ;;
            401)
                rm -f "$_rf_dest"
                echo "ERROR: Repo '${_rf_repo}': HTTP 401 Unauthorized (check token_file '${_rf_token_file}')." >&2
                return 1
                ;;
            416)
                if [ "$_rf_resume" = "1" ] && [ "$_rf_attempt" -eq 1 ]; then
                    rm -f "$_rf_dest"
                    _rf_attempt=$((_rf_attempt + 1))
                    continue
                fi
                return 1
                ;;
            *)
                return 1
                ;;
        esac
    done
    return 1
}

# Parse a single repo .conf file strictly with IFS='=' read -r (never sourced).
# Sets: _rc_name _rc_url _rc_pubkey _rc_token_file _rc_enabled
uny_parse_repo_conf() {
    _prc_file="$1"
    _prc_base="$(basename "$_prc_file")"
    _rc_name="${_prc_base%.conf}"
    _rc_url=""
    _rc_pubkey=""
    _rc_token_file=""
    _rc_enabled="true"

    while IFS='=' read -r _prc_k _prc_v || [ -n "$_prc_k" ]; do
        # Strip CR if present and trim surrounding spaces on key
        _prc_k="$(printf '%s' "$_prc_k" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        case "$_prc_k" in
            "" | \#*) continue ;;
        esac
        _prc_v="$(printf '%s' "$_prc_v" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        case "$_prc_k" in
            name) _rc_name="$_prc_v" ;;
            url) _rc_url="${_prc_v%/}" ;;
            pubkey) _rc_pubkey="$_prc_v" ;;
            token_file) _rc_token_file="$_prc_v" ;;
            enabled) _rc_enabled="$_prc_v" ;;
        esac
    done <"$_prc_file"

    case "$_rc_enabled" in
        true | TRUE | 1 | yes) _rc_enabled="true" ;;
        false | FALSE | 0 | no) _rc_enabled="false" ;;
        *)
            echo "ERROR: Invalid enabled='${_rc_enabled}' in ${_prc_file} (expected true or false)." >&2
            return 1
            ;;
    esac

    if [ "$_rc_enabled" = "false" ]; then
        return 0
    fi

    if [ -z "$_rc_url" ]; then
        echo "ERROR: Missing required 'url=' in ${_prc_file}." >&2
        return 1
    fi
    case "$_rc_url" in
        https://* | http://* | file://*) ;;
        *)
            echo "ERROR: Unsupported repo URL scheme in ${_prc_file}: ${_rc_url}" >&2
            return 1
            ;;
    esac
    if [ -z "$_rc_pubkey" ]; then
        echo "ERROR: Missing required 'pubkey=' in ${_prc_file}." >&2
        return 1
    fi
    return 0
}

# List enabled repos as tab-separated lines:
#   <name>\t<url>\t<pubkey>\t<token_file>
# Falls back to default public tree.unypkg.org if repos.d has no .conf files.
uny_list_enabled_repos() {
    _ler_dir="$(uny_repos_dir)"
    if uny_repo_has_confs; then
        for _ler_f in "$_ler_dir"/*.conf; do
            [ -f "$_ler_f" ] || continue
            uny_parse_repo_conf "$_ler_f" || return 1
            [ "$_rc_enabled" = "true" ] || continue
            printf '%s\t%s\t%s\t%s\n' "$_rc_name" "$_rc_url" "$_rc_pubkey" "$_rc_token_file"
        done
        return 0
    fi

    _ler_default_url="${UNY_INDEX_BASE_URL:-https://raw.githubusercontent.com/${UNY_TREE_REPO:-unypkg/tree}/${UNY_TREE_REF:-main}/harvest}"
    _ler_default_url="${_ler_default_url%/}"
    _ler_keys_dir="${UNY_KEYS_DIR:-/uny/etc/unypkg/keys}"
    _ler_pubkey=""
    if [ -s "${_ler_keys_dir}/current.pub" ]; then
        _ler_pubkey="${_ler_keys_dir}/current.pub"
    elif [ -s "${_ler_keys_dir}/next.pub" ]; then
        _ler_pubkey="${_ler_keys_dir}/next.pub"
    fi
    printf 'public\t%s\t%s\t\n' "$_ler_default_url" "$_ler_pubkey"
}

# Look up repo metadata (<url>\t<pubkey>\t<token_file>) by repo name.
uny_get_repo_by_name() {
    _gr_want="$1"
    uny_list_enabled_repos 2>/dev/null | awk -F'\t' -v want="$_gr_want" '$1 == want { print $2 "\t" $3 "\t" $4; exit }'
}

# Validate that a file looks like a non-empty rsign/minisign public key.
uny_validate_pubkey_file() {
    _vpk_file="$1"
    [ -s "$_vpk_file" ] || return 1
    awk '
        BEGIN { ok = 0; lines = 0 }
        {
            sub(/\r$/, "")
            if ($0 != "") lines++
            if ($0 ~ /^(RW|U0)[A-Za-z0-9+\/=]{16,}$/) ok = 1
        }
        END { exit(ok && lines >= 1 ? 0 : 1) }
    ' "$_vpk_file"
}

# List all configured repos (or default fallback) without printing token contents.
uny_repo_list() {
    _rl_dir="$(uny_repos_dir)"
    if uny_repo_has_confs; then
        printf '%-16s %-8s %-10s %s\n' "NAME" "ENABLED" "AUTH" "URL"
        for _rl_f in "$_rl_dir"/*.conf; do
            [ -f "$_rl_f" ] || continue
            uny_parse_repo_conf "$_rl_f" || return 1
            _rl_auth="none"
            [ -n "$_rc_token_file" ] && _rl_auth="token"
            printf '%-16s %-8s %-10s %s\n' "$_rc_name" "$_rc_enabled" "$_rl_auth" "$_rc_url"
        done
        return 0
    fi

    _rl_def_url="${UNY_INDEX_BASE_URL:-https://raw.githubusercontent.com/${UNY_TREE_REPO:-unypkg/tree}/${UNY_TREE_REF:-main}/harvest}"
    printf '%-16s %-8s %-10s %s\n' "NAME" "ENABLED" "AUTH" "URL"
    printf '%-16s %-8s %-10s %s\n' "public" "true" "none" "${_rl_def_url%/}"
}

# Add or update a repo under <repos_dir>/<priority>-<name>.conf.
uny_repo_add() {
    _ra_name=""
    _ra_url=""
    _ra_pubkey=""
    _ra_token_file=""
    _ra_token_stdin="0"
    _ra_priority="50"

    while [ $# -gt 0 ]; do
        case "$1" in
            --pubkey)
                [ $# -ge 2 ] || {
                    echo "ERROR: --pubkey requires a path or URL." >&2
                    return 1
                }
                _ra_pubkey="$2"
                shift 2
                ;;
            --token-file)
                [ $# -ge 2 ] || {
                    echo "ERROR: --token-file requires a path." >&2
                    return 1
                }
                _ra_token_file="$2"
                shift 2
                ;;
            --token-stdin)
                _ra_token_stdin="1"
                shift
                ;;
            --priority)
                [ $# -ge 2 ] || {
                    echo "ERROR: --priority requires a numeric prefix (e.g. 50)." >&2
                    return 1
                }
                _ra_priority="$2"
                shift 2
                ;;
            -*)
                echo "ERROR: Unknown option for 'unyp repo add': $1" >&2
                return 1
                ;;
            *)
                if [ -z "$_ra_name" ]; then
                    _ra_name="$1"
                elif [ -z "$_ra_url" ]; then
                    _ra_url="$1"
                else
                    echo "ERROR: Unexpected argument for 'unyp repo add': $1" >&2
                    return 1
                fi
                shift
                ;;
        esac
    done

    if [ -z "$_ra_name" ] || [ -z "$_ra_url" ]; then
        echo "Usage: unyp repo add <name> <url> [--pubkey <path|url>] [--token-file <path> | --token-stdin] [--priority <NN>]" >&2
        return 1
    fi

    case "$_ra_name" in
        *[!a-zA-Z0-9._-]* | "." | "..")
            echo "ERROR: Invalid repo name '${_ra_name}' (allowed: a-z A-Z 0-9 . _ -)." >&2
            return 1
            ;;
    esac

    case "$_ra_priority" in
        "" | *[!0-9]*)
            echo "ERROR: Invalid priority '${_ra_priority}' (expected digits, e.g. 50)." >&2
            return 1
            ;;
    esac

    _ra_url="${_ra_url%/}"
    case "$_ra_url" in
        https://* | http://* | file://*) ;;
        *)
            echo "ERROR: Unsupported repo URL '${_ra_url}' (expected https://, http://, or file://)." >&2
            return 1
            ;;
    esac

    if [ "$_ra_token_stdin" = "1" ] && [ -n "$_ra_token_file" ]; then
        echo "ERROR: Use either --token-file or --token-stdin, not both." >&2
        return 1
    fi

    _ra_rdir="$(uny_repos_dir)"
    _ra_kdir="$(uny_repo_keys_dir)"
    _ra_tdir="$(uny_repo_tokens_dir)"
    mkdir -p "$_ra_rdir" "$_ra_kdir" || return 1

    _ra_final_token=""
    if [ "$_ra_token_stdin" = "1" ]; then
        mkdir -p "$_ra_tdir" || return 1
        _ra_final_token="${_ra_tdir}/${_ra_name}.token"
        _ra_tok_tmp="${_ra_final_token}.tmp.$$"
        _ra_old_umask="$(umask)"
        umask 077
        cat >"$_ra_tok_tmp"
        chmod 0600 "$_ra_tok_tmp" 2>/dev/null || true
        umask "$_ra_old_umask"
        if ! uny_read_token_file "$_ra_tok_tmp" "$_ra_name" >/dev/null; then
            rm -f "$_ra_tok_tmp"
            return 1
        fi
        mv -f "$_ra_tok_tmp" "$_ra_final_token"
    elif [ -n "$_ra_token_file" ]; then
        uny_read_token_file "$_ra_token_file" "$_ra_name" >/dev/null || return 1
        _ra_final_token="$_ra_token_file"
    fi

    _ra_final_key="${_ra_kdir}/${_ra_name}.pub"
    _ra_key_tmp="${_ra_final_key}.tmp.$$"
    rm -f "$_ra_key_tmp"
    if [ -n "$_ra_pubkey" ]; then
        case "$_ra_pubkey" in
            https://* | http://* | file://*)
                if ! uny_repo_fetch "$_ra_pubkey" "$_ra_key_tmp" "" "$_ra_final_token" "$_ra_name" "" 0; then
                    rm -f "$_ra_key_tmp"
                    echo "ERROR: Failed to fetch pubkey from ${_ra_pubkey}" >&2
                    return 1
                fi
                ;;
            *)
                if [ ! -f "$_ra_pubkey" ] || [ ! -r "$_ra_pubkey" ]; then
                    echo "ERROR: Pubkey file not found or not readable: ${_ra_pubkey}" >&2
                    return 1
                fi
                cp -f "$_ra_pubkey" "$_ra_key_tmp" || return 1
                ;;
        esac
    else
        _ra_key_url="${_ra_url}/keys/current.pub"
        if ! uny_repo_fetch "$_ra_key_url" "$_ra_key_tmp" "" "$_ra_final_token" "$_ra_name" "" 0; then
            rm -f "$_ra_key_tmp"
            echo "ERROR: Failed to auto-fetch pubkey from ${_ra_key_url} (pass --pubkey to specify it)." >&2
            return 1
        fi
    fi

    if ! uny_validate_pubkey_file "$_ra_key_tmp"; then
        rm -f "$_ra_key_tmp"
        echo "ERROR: Downloaded/provided public key for repo '${_ra_name}' does not look like a valid rsign public key." >&2
        return 1
    fi
    chmod 0644 "$_ra_key_tmp" 2>/dev/null || true
    mv -f "$_ra_key_tmp" "$_ra_final_key"

    _ra_conf="${_ra_rdir}/${_ra_priority}-${_ra_name}.conf"
    _ra_conf_tmp="${_ra_conf}.tmp.$$"
    {
        printf 'name=%s\n' "$_ra_name"
        printf 'url=%s\n' "$_ra_url"
        printf 'pubkey=%s\n' "$_ra_final_key"
        [ -n "$_ra_final_token" ] && printf 'token_file=%s\n' "$_ra_final_token"
        printf 'enabled=true\n'
    } >"$_ra_conf_tmp"
    chmod 0644 "$_ra_conf_tmp" 2>/dev/null || true
    mv -f "$_ra_conf_tmp" "$_ra_conf"
    echo "Added repo '${_ra_name}' -> ${_ra_conf}"
}

# Remove a configured repo config and cache; purge keys/tokens only with --purge.
uny_repo_rm() {
    _rr_purge="0"
    _rr_name=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --purge)
                _rr_purge="1"
                shift
                ;;
            -*)
                echo "ERROR: Unknown option for 'unyp repo rm': $1" >&2
                return 1
                ;;
            *)
                _rr_name="$1"
                shift
                ;;
        esac
    done

    if [ -z "$_rr_name" ]; then
        echo "Usage: unyp repo rm [--purge] <name>" >&2
        return 1
    fi

    _rr_rdir="$(uny_repos_dir)"
    _rr_removed=0
    if [ -d "$_rr_rdir" ]; then
        for _rr_f in "$_rr_rdir"/*-"${_rr_name}".conf "$_rr_rdir/${_rr_name}.conf"; do
            if [ -f "$_rr_f" ]; then
                rm -f "$_rr_f"
                echo "Removed $_rr_f"
                _rr_removed=1
            fi
        done
    fi

    _rr_cache="$(uny_repos_cache_dir)/${_rr_name}"
    if [ -d "$_rr_cache" ]; then
        rm -rf "$_rr_cache"
    fi

    if [ "$_rr_purge" = "1" ]; then
        rm -f "$(uny_repo_keys_dir)/${_rr_name}.pub" "$(uny_repo_tokens_dir)/${_rr_name}.token"
    fi

    if [ "$_rr_removed" -eq 0 ]; then
        echo "ERROR: Repo '${_rr_name}' not found in ${_rr_rdir}." >&2
        return 1
    fi
    return 0
}

uny_repo_cmd() {
    _rc_sub="${1:-list}"
    [ $# -gt 0 ] && shift
    case "$_rc_sub" in
        list | ls)
            uny_repo_list
            ;;
        add)
            uny_repo_add "$@"
            ;;
        rm | remove | del)
            uny_repo_rm "$@"
            ;;
        *)
            echo "Usage: unyp repo {list|add|rm} [args...]" >&2
            return 1
            ;;
    esac
}
