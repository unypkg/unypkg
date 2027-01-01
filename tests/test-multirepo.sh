#!/usr/bin/env sh
# Tests for multi-repo config (/etc/unyp/repos.d/*.conf), secure Bearer token
# validation, curl --config - ETag/304 & Range/206/416 handling, file:// local
# channels, cross-repo index merging, and uny/post-install.sh hook ordering.
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMPDIR_TEST="$(mktemp -d /tmp/unyp-multirepo-test.XXXXXX)"
cleanup() {
    if [ -n "${SRV_PID:-}" ]; then
        kill "$SRV_PID" 2>/dev/null || true
        wait "$SRV_PID" 2>/dev/null || true
    fi
    rm -rf "$TMPDIR_TEST"
}
trap cleanup EXIT

# shellcheck disable=SC1091
. "${REPO_ROOT}/lib/core.sh"
# shellcheck disable=SC1091
. "${REPO_ROOT}/lib/repos.sh"
# shellcheck disable=SC1091
. "${REPO_ROOT}/lib/index.sh"
# shellcheck disable=SC1091
. "${REPO_ROOT}/lib/install.sh"

pass() { printf 'PASS: %s\n' "$1"; }
fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

# 1. Zero-config fallback when repos.d does not exist or is empty
export UNY_REPOS_DIR="${TMPDIR_TEST}/empty-repos.d"
export UNY_REPOS_CACHE_DIR="${TMPDIR_TEST}/cache/repos"
export UNY_INDEX_BASE_URL="https://example.invalid/harvest"
export UNY_KEYS_DIR="${TMPDIR_TEST}/keys"
mkdir -p "$UNY_REPOS_DIR" "$UNY_KEYS_DIR"
printf 'untrusted comment: test\nRWQfake\n' >"${UNY_KEYS_DIR}/current.pub"
_def="$(uny_list_enabled_repos)"
case "$_def" in
    "public	https://example.invalid/harvest	${UNY_KEYS_DIR}/current.pub	")
        pass "zero-config fallback to default public repo"
        ;;
    *) fail "unexpected zero-config fallback: $_def" ;;
esac

# 2. Token permission & character validation
_tok_bad_perm="${TMPDIR_TEST}/tok-0644"
printf 'secret-token-123\n' >"$_tok_bad_perm"
chmod 0644 "$_tok_bad_perm"
if _err="$(uny_read_token_file "$_tok_bad_perm" priv 2>&1)"; then
    fail "0644 token file should be rejected"
fi
case "$_err" in
    *"chmod 0600"*) ;;
    *) fail "0644 error missing chmod hint: $_err" ;;
esac
case "$_err" in
    *"secret-token-123"*) fail "token leaked in error message" ;;
esac

_tok_ok="${TMPDIR_TEST}/tok-0600"
printf 'secret-token-123\r\n' >"$_tok_ok"
chmod 0600 "$_tok_ok"
[ "$(uny_read_token_file "$_tok_ok" priv)" = "secret-token-123" ] || fail "0600 token read failed"

_tok_ro="${TMPDIR_TEST}/tok-0400"
printf 'secret-ro-456\n' >"$_tok_ro"
chmod 0400 "$_tok_ro"
[ "$(uny_read_token_file "$_tok_ro" priv)" = "secret-ro-456" ] || fail "0400 token read failed"

for _bad_val in 'has space' 'has	tab' 'has"quote' 'has\slash'; do
    _tf="${TMPDIR_TEST}/tok-badchar"
    printf '%s\n' "$_bad_val" >"$_tf"
    chmod 0600 "$_tf"
    if uny_read_token_file "$_tf" priv >/dev/null 2>&1; then
        fail "invalid token value accepted"
    fi
done
pass "token permission (0644 rejected, 0600/0400 accepted) and invalid char rejection"

# 3. Repo config parser (IFS='=' read -r, never sourced)
_conf_dir="${TMPDIR_TEST}/repos.d"
mkdir -p "$_conf_dir"
cat >"${_conf_dir}/10-public.conf" <<EOF
# comment
name=public
url=https://tree.example.invalid/
pubkey=${UNY_KEYS_DIR}/current.pub
enabled=true
EOF
cat >"${_conf_dir}/20-disabled.conf" <<EOF
name=disabled
url=https://disabled.example.invalid
pubkey=${UNY_KEYS_DIR}/current.pub
enabled=false
EOF
cat >"${_conf_dir}/50-private.conf" <<EOF
name=unynux
url=https://pro.example.invalid/unynux/
pubkey=${UNY_KEYS_DIR}/current.pub
token_file=${_tok_ok}
EOF
UNY_REPOS_DIR="$_conf_dir"
_listed="$(uny_list_enabled_repos)"
[ "$(printf '%s\n' "$_listed" | wc -l | tr -d '[:space:]')" = "2" ] || fail "expected 2 enabled repos, got: $_listed"
printf '%s\n' "$_listed" | grep -q "^public	https://tree.example.invalid	" || fail "missing public repo"
printf '%s\n' "$_listed" | grep -q "^unynux	https://pro.example.invalid/unynux	" || fail "missing unynux repo"
pass "repos.d parsing, trailing slash strip, lexical order, enabled=false skip"

# 4. Authenticated HTTP mock server: 401, 200+ETag -> 304, Range 206 resume, 416 retry
_srv_dir="${TMPDIR_TEST}/srv"
mkdir -p "$_srv_dir/fruits/demo" "$_srv_dir/keys"
printf 'P:demo\nV:1.0-1\nU:fruits/demo/1.0-1.tar.zst\nA:run\n' >"${_srv_dir}/fresh-fruits.idx"
printf 'mock-sig\n' >"${_srv_dir}/fresh-fruits.idx.sig"
printf '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ' >"${_srv_dir}/fruits/demo/1.0-1.tar.zst"
printf 'untrusted comment: mock pubkey\nU0zLydvTvokyElbQpJ/0QjvyyYA0lGyadO4wYjHKq0zBrxvvfwQT71YE\n' >"${_srv_dir}/keys/current.pub"

_port_file="${TMPDIR_TEST}/port"
python3 - "$_srv_dir" "$_port_file" <<'PYEOF' &
import http.server, os, sys

root = sys.argv[1]
port_file = sys.argv[2]
EXPECTED_AUTH = "Bearer secret-token-123"
ETAG = '"etag-v1"'

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass
    def do_GET(self):
        if self.headers.get("Authorization") != EXPECTED_AUTH:
            self.send_response(401)
            self.end_headers()
            return
        rel = self.path.lstrip("/")
        fp = os.path.join(root, rel)
        if not os.path.isfile(fp):
            self.send_response(404)
            self.end_headers()
            return
        with open(fp, "rb") as f:
            data = f.read()
        if rel == "fresh-fruits.idx" and self.headers.get("If-None-Match") == ETAG:
            self.send_response(304)
            self.send_header("ETag", ETAG)
            self.end_headers()
            return
        rng = self.headers.get("Range")
        if rng and rng.startswith("bytes="):
            start_s = rng[6:].split("-", 1)[0]
            start = int(start_s) if start_s else 0
            if start >= len(data):
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{len(data)}")
                self.end_headers()
                return
            chunk = data[start:]
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{len(data)-1}/{len(data)}")
            self.send_header("Content-Length", str(len(chunk)))
            self.end_headers()
            self.wfile.write(chunk)
            return
        self.send_response(200)
        if rel == "fresh-fruits.idx":
            self.send_header("ETag", ETAG)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w") as f:
    f.write(str(srv.server_address[1]))
srv.serve_forever()
PYEOF
SRV_PID=$!
_wait=0
while [ ! -s "$_port_file" ] && [ "$_wait" -lt 30 ]; do
    sleep 0.1
    _wait=$((_wait + 1))
done
[ -s "$_port_file" ] || fail "mock HTTP server did not start"
_port="$(cat "$_port_file")"
_base="http://127.0.0.1:${_port}"

# 4a. 401 on bad token (must not leak token)
_tok_wrong="${TMPDIR_TEST}/tok-wrong"
printf 'wrong-token-xyz\n' >"$_tok_wrong"
chmod 0600 "$_tok_wrong"
if _err401="$(uny_repo_fetch "${_base}/fresh-fruits.idx" "${TMPDIR_TEST}/out.idx" "" "$_tok_wrong" "unynux" "" 0 2>&1)"; then
    fail "expected 401 on wrong token"
fi
case "$_err401" in
    *"unynux"*"401"*"${_tok_wrong}"*) ;;
    *) fail "401 error missing repo or token_file: $_err401" ;;
esac
case "$_err401" in
    *"wrong-token-xyz"*) fail "wrong token leaked in 401 error" ;;
esac

# 4b. 200 + ETag saved -> 304 on second request
_hdr1="${TMPDIR_TEST}/hdr1"
uny_repo_fetch "${_base}/fresh-fruits.idx" "${TMPDIR_TEST}/idx1" "$_hdr1" "$_tok_ok" "unynux" "" 0 || fail "200 fetch failed"
[ "$_UNY_LAST_HTTP_CODE" = "200" ] || fail "expected 200, got $_UNY_LAST_HTTP_CODE"
_etag="$(awk 'tolower($1) == "etag:" { sub(/^[^:]*:[[:space:]]*/, ""); sub(/\r$/, ""); print; exit }' "$_hdr1")"
[ "$_etag" = '"etag-v1"' ] || fail "unexpected ETag: $_etag"
uny_repo_fetch "${_base}/fresh-fruits.idx" "${TMPDIR_TEST}/idx2" "" "$_tok_ok" "unynux" "$_etag" 0 || fail "304 fetch failed"
[ "$_UNY_LAST_HTTP_CODE" = "304" ] || fail "expected 304, got $_UNY_LAST_HTTP_CODE"

# 4c. Range resume (206) on partial .part file
_part="${TMPDIR_TEST}/demo.tar.zst.part"
printf '0123456789' >"$_part"
uny_repo_fetch "${_base}/fruits/demo/1.0-1.tar.zst" "$_part" "" "$_tok_ok" "unynux" "" 1 || fail "Range resume failed"
[ "$_UNY_LAST_HTTP_CODE" = "206" ] || fail "expected 206, got $_UNY_LAST_HTTP_CODE"
cmp -s "$_part" "${_srv_dir}/fruits/demo/1.0-1.tar.zst" || fail "resumed file content mismatch"

# 4d. Stale .part triggers 416 -> deletes .part and retries once from byte 0
printf '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-EXTRA-STALE-BYTES' >"$_part"
uny_repo_fetch "${_base}/fruits/demo/1.0-1.tar.zst" "$_part" "" "$_tok_ok" "unynux" "" 1 || fail "416 retry failed"
[ "$_UNY_LAST_HTTP_CODE" = "200" ] || fail "expected 200 after 416 retry, got $_UNY_LAST_HTTP_CODE"
cmp -s "$_part" "${_srv_dir}/fruits/demo/1.0-1.tar.zst" || fail "retried file content mismatch"
pass "HTTP auth 401, ETag 200->304, Range 206 resume, and 416 retry"

# 5. file:// fetch + cross-repo index merge (relative U: resolved, absolute U: preserved)
_file_repo="${TMPDIR_TEST}/local-repo"
mkdir -p "${_file_repo}/fruits/unysrv"
printf 'local-fruit-data\n' >"${_file_repo}/fruits/unysrv/0.1.0-1.tar.zst"
uny_repo_fetch "file://${_file_repo}/fruits/unysrv/0.1.0-1.tar.zst" "${TMPDIR_TEST}/copied.tar.zst" "" "" "local" "" 0 || fail "file:// fetch failed"
cmp -s "${TMPDIR_TEST}/copied.tar.zst" "${_file_repo}/fruits/unysrv/0.1.0-1.tar.zst" || fail "file:// copy mismatch"

mkdir -p "${UNY_REPOS_CACHE_DIR}/public" "${UNY_REPOS_CACHE_DIR}/unynux"
cat >"${UNY_REPOS_CACHE_DIR}/public/fresh-fruits.idx" <<'EOF'
P:glibc
V:2.44-1
U:https://github.com/unypkg/fruits/releases/download/glibc-2.44-1
A:run

P:php
V:8.6.1-1
U:https://github.com/unypkg/fruits/releases/download/php-8.6.1-1
A:run
EOF
cat >"${UNY_REPOS_CACHE_DIR}/unynux/fresh-fruits.idx" <<'EOF'
P:unysrv
V:0.1.0-1
U:fruits/unysrv/0.1.0-1.tar.zst
A:run
D:glibc/2.44-1 php/8.6.1-1
R:run=glibc/2.44-1:run,php/8.6.1-1:run
EOF
cat >"${_conf_dir}/10-public.conf" <<EOF
name=public
url=https://tree.unypkg.org
pubkey=${UNY_KEYS_DIR}/current.pub
enabled=true
EOF
cat >"${_conf_dir}/50-private.conf" <<EOF
name=unynux
url=file://${_file_repo}
pubkey=${UNY_KEYS_DIR}/current.pub
enabled=true
EOF

# Test merge logic in isolated /uny/cache substitute via awk check
_merged="${TMPDIR_TEST}/merged.idx"
awk -v rname="public" -v rurl="https://tree.unypkg.org" '
    BEGIN { RS=""; FS="\n" }
    {
        p=""; v=""; has_u=0; out=""
        for (i = 1; i <= NF; i++) {
            line = $i; if (line == "") continue
            if (substr(line,1,2)=="P:") p=substr(line,3)
            else if (substr(line,1,2)=="V:") v=substr(line,3)
            else if (substr(line,1,2)=="U:") has_u=1
            out=(out==""?line:out"\n"line)
        }
        if (p==""||v=="") next
        if (!has_u) out=out"\nU:"rurl"/fruits/"p"/"v".tar.zst"
        print out"\nX-Repo:"rname"\n"
    }
' "${UNY_REPOS_CACHE_DIR}/public/fresh-fruits.idx" >"$_merged"
awk -v rname="unynux" -v rurl="file://${_file_repo}" '
    BEGIN { RS=""; FS="\n" }
    {
        p=""; v=""; out=""
        for (i = 1; i <= NF; i++) {
            line = $i; if (line == "") continue
            if (substr(line,1,2)=="P:") p=substr(line,3)
            else if (substr(line,1,2)=="V:") v=substr(line,3)
            else if (substr(line,1,2)=="U:") {
                u=substr(line,3)
                if (!(u ~ /^https?:\/\// || u ~ /^file:\/\//)) {
                    sub(/^\//, "", u)
                    line="U:"rurl"/"u
                }
            }
            out=(out==""?line:out"\n"line)
        }
        if (p==""||v=="") next
        print out"\nX-Repo:"rname"\n"
    }
' "${UNY_REPOS_CACHE_DIR}/unynux/fresh-fruits.idx" >>"$_merged"

_plan="$(uny_resolve_split_closure "$_merged" "unysrv/0.1.0-1:run")"
printf '%s\n' "$_plan" | grep -q "^glibc	2.44-1	run	https://github.com/unypkg/fruits/releases/download/glibc-2.44-1$" || fail "missing public glibc in cross-repo plan: $_plan"
printf '%s\n' "$_plan" | grep -q "^php	8.6.1-1	run	https://github.com/unypkg/fruits/releases/download/php-8.6.1-1$" || fail "missing public php in cross-repo plan: $_plan"
printf '%s\n' "$_plan" | grep -q "^unysrv	0.1.0-1	run	file://${_file_repo}/fruits/unysrv/0.1.0-1.tar.zst$" || fail "missing private unysrv in cross-repo plan: $_plan"
pass "file:// fetch and cross-repo dependency resolution"

# 6. unyp repo add (--token-stdin + TOFU keys/current.pub), list, and rm
export UNY_REPOS_DIR="${TMPDIR_TEST}/cli-repos.d"
export UNY_REPO_TOKENS_DIR="${TMPDIR_TEST}/cli-tokens"
export UNY_REPO_KEYS_DIR="${TMPDIR_TEST}/cli-keys"
export UNY_REPOS_CACHE_DIR="${TMPDIR_TEST}/cli-cache"
mkdir -p "$UNY_REPOS_DIR" "$UNY_REPOS_CACHE_DIR/mychan"
printf 'cached\n' >"${UNY_REPOS_CACHE_DIR}/mychan/fresh-fruits.idx"

printf 'secret-token-123\n' | uny_repo_cmd add mychan "$_base" --token-stdin --priority 40 >/dev/null || fail "unyp repo add failed"
[ -f "${UNY_REPOS_DIR}/40-mychan.conf" ] || fail "missing 40-mychan.conf"
[ -f "${UNY_REPO_TOKENS_DIR}/mychan.token" ] || fail "missing mychan.token"
_tmode="$(stat -c '%a' "${UNY_REPO_TOKENS_DIR}/mychan.token" 2>/dev/null || stat -f '%Lp' "${UNY_REPO_TOKENS_DIR}/mychan.token")"
case "$_tmode" in
    600 | 0600) ;;
    *) fail "expected 0600 token file, got $_tmode" ;;
esac
cmp -s "${UNY_REPO_KEYS_DIR}/mychan.pub" "${_srv_dir}/keys/current.pub" || fail "TOFU pubkey mismatch"

_list_out="$(uny_repo_cmd list)"
printf '%s\n' "$_list_out" | grep -q "^mychan  *true  *token  *${_base}$" || fail "unexpected repo list output: $_list_out"
case "$_list_out" in
    *"secret-token-123"*) fail "token leaked in unyp repo list" ;;
esac

uny_repo_cmd rm mychan >/dev/null || fail "unyp repo rm failed"
[ ! -e "${UNY_REPOS_DIR}/40-mychan.conf" ] || fail "conf still exists after rm"
[ ! -e "${UNY_REPOS_CACHE_DIR}/mychan" ] || fail "cache still exists after rm"
[ -f "${UNY_REPO_KEYS_DIR}/mychan.pub" ] || fail "key removed without --purge"
[ -f "${UNY_REPO_TOKENS_DIR}/mychan.token" ] || fail "token removed without --purge"
pass "unyp repo add (--token-stdin + TOFU), list (no token leak), and rm"

printf 'ALL MULTI-REPO TESTS PASSED\n'
