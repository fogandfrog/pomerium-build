#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/upstream/internal/analytics" "$fixture/upstream/pkg/envoy/files"
cat > "$fixture/bin/git" <<'MOCK'
#!/usr/bin/env bash
case "${3:-}" in
  rev-parse) printf '%040d\n' 1 ;;
  *) exit 2 ;;
esac
MOCK
chmod +x "$fixture/bin/git"
export PATH="$fixture/bin:$PATH"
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
# Repeated preparation is safe now that no source patch is applied.
"$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit"
cmp "$fixture/envoy.go" "$fixture/upstream/pkg/envoy/envoy.go"
cmp "$fixture/dynamic_extensions.go" "$fixture/upstream/pkg/envoy/dynamic_extensions.go"
test "$(cat "$fixture/upstream/go.mod")" = 'module fixture'
printf 'restricted license\n' > "$fixture/upstream/LICENSE"
if "$ROOT/scripts/prepare-source" "$fixture/upstream" "$commit" >/dev/null 2>&1; then echo 'License change must fail' >&2; exit 1; fi
cp "$ROOT/LICENSE" "$fixture/upstream/LICENSE"
if "$ROOT/scripts/prepare-source" "$fixture/upstream" bad-commit >/dev/null 2>&1; then echo 'Checkout mismatch must fail' >&2; exit 1; fi
echo 'Preparation passed: upstream source and module untouched; license and checkout mismatches rejected'
