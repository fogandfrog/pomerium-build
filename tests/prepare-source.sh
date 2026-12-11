#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
real_git=$(command -v git)
mkdir -p "$fixture/bin" "$fixture/upstream/internal/analytics" "$fixture/upstream/internal/encoding/jws" "$fixture/upstream/pkg/envoy/files"
cat > "$fixture/bin/git" <<'MOCK'
#!/usr/bin/env bash
case "${3:-}" in
  rev-parse) printf '%040d\n' 1 ;;
  apply) exec "$REAL_GIT" "$@" ;;
  *) exit 2 ;;
esac
MOCK
chmod +x "$fixture/bin/git"
export REAL_GIT="$real_git" PATH="$fixture/bin:$PATH"
cp "$ROOT/LICENSE" "$fixture/upstream/LICENSE"
touch "$fixture/upstream/pkg/envoy/files/files_linux_amd64.go"
printf 'module fixture\n' > "$fixture/upstream/go.mod"
printf -v commit '%040d' 1
# Preparation must preserve upstream implementation files. The connection
# regression runs against the complete selected upstream functions separately.
printf 'upstream readiness implementation\n' > "$fixture/upstream/pkg/envoy/envoy.go"
printf 'upstream extension implementation\n' > "$fixture/upstream/pkg/envoy/dynamic_extensions.go"
cp "$fixture/upstream/pkg/envoy/envoy.go" "$fixture/envoy.go"
cp "$fixture/upstream/pkg/envoy/dynamic_extensions.go" "$fixture/dynamic_extensions.go"
"$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit"
test -f "$fixture/upstream/internal/analytics/independent_source_build_test.go"
test -f "$fixture/upstream/independent-build/embed-envoy/main.go"
test -f "$fixture/upstream/pkg/envoy/independent_admin_connections_test.go"
test -f "$fixture/upstream/internal/encoding/jws/independent_session_decoder_test.go"
# Repeated preparation is safe, and a source without go-jose v3 is not patched.
"$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit"
cmp "$fixture/envoy.go" "$fixture/upstream/pkg/envoy/envoy.go"
cmp "$fixture/dynamic_extensions.go" "$fixture/upstream/pkg/envoy/dynamic_extensions.go"
test "$(cat "$fixture/upstream/go.mod")" = 'module fixture'
# The go-jose pin applies to the vulnerable version only, whatever the commit
# and neighboring requirements; repeating it is a no-op.
jose=github.com/go-jose/go-jose/v3
fixed=v3.0.6-0.20261030183946-0e502b87c7aa
write_modules() {
    printf 'module fixture\n\nrequire (\n\texample.com/a v1.0.0\n\t%s %s\n\texample.com/b v1.0.0\n)\n' "$jose" "$1" > "$fixture/upstream/go.mod"
    { echo 'example.com/a v1.0.0 h1:a='; sed -n 's/^-\(github.com.*\)/\1/p' "$ROOT/config/patches/go-jose-v3.patch"; echo 'example.com/b v1.0.0 h1:b='; } > "$fixture/upstream/go.sum"
}
write_modules v3.0.5
"$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit"
"$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit"
grep -Fxq "$(printf '\t%s %s' "$jose" "$fixed")" "$fixture/upstream/go.mod"
test "$(grep -Fc "$jose $fixed" "$fixture/upstream/go.sum")" = 2
if grep -Fq "$jose v3.0.5" "$fixture/upstream/go.mod" "$fixture/upstream/go.sum"; then echo 'Vulnerable go-jose must be replaced' >&2; exit 1; fi
# Never override another v3 version, a replacement, or unexpected checksums.
reject_modules() {
    cp "$fixture/upstream/go.mod" "$fixture/go.mod"
    if "$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit" >/dev/null 2>&1; then echo "$1 must fail" >&2; exit 1; fi
    cmp "$fixture/go.mod" "$fixture/upstream/go.mod"
}
write_modules v3.0.6
reject_modules 'Unreviewed go-jose version'
write_modules v3.0.5
printf 'replace %s => example.com/fork v1.0.0\n' "$jose" >> "$fixture/upstream/go.mod"
reject_modules 'go-jose replacement'
write_modules v3.0.5
sed -i 's/h1:BLLJ/h1:XXXX/' "$fixture/upstream/go.sum"
reject_modules 'Unexpected go-jose checksum'
printf 'module fixture\n' > "$fixture/upstream/go.mod"
# The cross-spawn backport applies to 7.0.6 only, per lockfile, whatever the
# commit; repeating it is a no-op, later versions are left alone, and any other
# version stops.
spawn_patch="$ROOT/config/patches/cross-spawn.patch"
ui_lock=ui/package-lock.json
mcp_lock=internal/acceptance/suites/mcp/upstream/package-lock.json
vulnerable=$(sed -n 's/^-      "integrity": "\(.*\)",$/\1/p' "$spawn_patch" | head -n1)
fixed=$(sed -n 's/^+      "integrity": "\(.*\)",$/\1/p' "$spawn_patch" | head -n1)
write_lock() { # LOCKFILE VERSION INTEGRITY: the hunk's context differs per file.
    local next='"license": "MIT",'
    if [[ $1 == "$ui_lock" ]]; then next='"dev": true,'; fi
    mkdir -p "$(dirname "$fixture/upstream/$1")"
    printf '{\n  "packages": {\n    "node_modules/cross-spawn": {\n      "version": "%s",\n      "resolved": "https://registry.npmjs.org/cross-spawn/-/cross-spawn-%s.tgz",\n      "integrity": "%s",\n      %s\n      "engines": {}\n    }\n  }\n}\n' \
        "$2" "$2" "$3" "$next" > "$fixture/upstream/$1"
}
locked() { jq -r '.packages["node_modules/cross-spawn"] | "\(.version) \(.integrity)"' "$fixture/upstream/$1"; }
write_lock "$ui_lock" 7.0.6 "$vulnerable"
write_lock "$mcp_lock" 7.0.6 "$vulnerable"
"$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit"
"$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit"
test "$(locked "$ui_lock")" = "7.1.2 $fixed"
test "$(locked "$mcp_lock")" = "7.1.2 $fixed"
write_lock "$ui_lock" 7.1.3 sha512-later
write_lock "$mcp_lock" 7.0.6 "$vulnerable"
cp "$fixture/upstream/$ui_lock" "$fixture/ui-lock.json"
"$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit"
cmp "$fixture/ui-lock.json" "$fixture/upstream/$ui_lock"
test "$(locked "$mcp_lock")" = "7.1.2 $fixed"
reject_lock() {
    cp "$fixture/upstream/$ui_lock" "$fixture/ui-lock.json"
    if "$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit" >/dev/null 2>&1; then echo "$1 must fail" >&2; exit 1; fi
    cmp "$fixture/ui-lock.json" "$fixture/upstream/$ui_lock"
}
write_lock "$ui_lock" 7.0.5 sha512-older
reject_lock 'Unreviewed cross-spawn version'
write_lock "$ui_lock" 7.0.6 sha512-unexpected
reject_lock 'Unexpected cross-spawn checksum'
write_lock "$ui_lock" 7.1.2 "$fixed"
jq '.packages["node_modules/eslint/node_modules/cross-spawn"] = {version: "7.0.5"}' "$fixture/upstream/$ui_lock" > "$fixture/nested.json"
mv "$fixture/nested.json" "$fixture/upstream/$ui_lock"
reject_lock 'Nested unreviewed cross-spawn version'
rm -r "$fixture/upstream/ui" "$fixture/upstream/internal/acceptance"
printf 'restricted license\n' > "$fixture/upstream/LICENSE"
if "$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit" >/dev/null 2>&1; then echo 'License change must fail' >&2; exit 1; fi
cp "$ROOT/LICENSE" "$fixture/upstream/LICENSE"
if "$ROOT/scripts/prepare-source" "$fixture/upstream" bad-commit >/dev/null 2>&1; then echo 'Checkout mismatch must fail' >&2; exit 1; fi
echo 'Preparation passed: upstream source untouched beyond the go-jose and cross-spawn pins; unreviewed go-jose and cross-spawn, license and checkout mismatches rejected'
