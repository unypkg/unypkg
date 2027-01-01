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
