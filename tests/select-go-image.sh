#!/usr/bin/env bash
# Test Go image selection without network or registry access.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/upstream"
cat > "$fixture/bin/curl" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$RELEASES"
MOCK
cat > "$fixture/bin/docker" <<'MOCK'
#!/usr/bin/env bash
# docker buildx imagetools inspect TAG --format ...
[[ "$1 $2 $3" == 'buildx imagetools inspect' ]] || exit 2
for tag in $DENIED; do
    if [[ $4 == "golang:$tag-bookworm" ]]; then echo 'ERROR: unexpected status: 401 Unauthorized' >&2; exit 1; fi
done
for tag in $PUBLISHED; do
    if [[ $4 == "golang:$tag-bookworm" ]]; then printf 'sha256:%064d\n' "${tag//./}"; exit 0; fi
done
echo "ERROR: $4: not found" >&2
exit 1
MOCK
chmod +x "$fixture/bin/curl" "$fixture/bin/docker"
export PATH="$fixture/bin:$PATH" DENIED=
export RELEASES='[{"version":"go1.27.7","stable":false},{"version":"go1.27.6","stable":true},{"version":"go1.26.12","stable":true},{"version":"go1.28rc1","stable":false}]'
select_image() { "$ROOT/scripts/select-go-image" "$fixture/upstream" 2>/dev/null; }
expect() { # GO_LINE PUBLISHED_PATCHES EXPECTED_TAG
    printf 'go %s\n\nuse ./a\n' "$1" > "$fixture/upstream/go.work"
    export PUBLISHED=$2
    local digest
    printf -v digest 'sha256:%064d' "${3//./}"
    [[ $(select_image) == "golang:$3-bookworm@$digest" ]] || { echo "go $1 with images $2 must select $3" >&2; exit 1; }
}
reject() { # GO_LINE PUBLISHED_PATCHES REASON
    printf 'go %s\n' "$1" > "$fixture/upstream/go.work"
    export PUBLISHED=$2
    if select_image >/dev/null; then echo "$3 must fail" >&2; exit 1; fi
}
# The newest patch of the declared minor version, never another minor version.
expect 1.27.5 '1.27.5 1.27.6 1.28.0' 1.27.6
expect 1.27 '1.27.6' 1.27.6
expect 1.26.3 '1.26.12 1.27.6' 1.26.12
# An unpublished image falls back to the newest patch that meets the minimum.
expect 1.27.5 '1.27.5' 1.27.5
reject 1.27.6 '1.27.5' 'An image below the declared minimum'
reject 1.25.4 '1.25.4' 'An unsupported minor version'
reject 1.28rc1 '1.28rc1' 'A prerelease go line'
reject '' '1.27.6' 'A missing go line'
# A registry error stops selection instead of falling back to an older patch.
DENIED=1.27.6 reject 1.27.5 '1.27.5' 'Registry failure'
# Without go.work, go.mod declares the version.
rm "$fixture/upstream/go.work"
printf 'module fixture\n\ngo 1.26.1\n\ntoolchain go1.27.6\n' > "$fixture/upstream/go.mod"
export PUBLISHED='1.26.12 1.27.6'
[[ $(select_image) == "golang:1.26.12-bookworm@sha256:$(printf '%064d' 12612)" ]]
echo 'Go image selection passed: newest patch, registry lag, go.mod fallback; unsupported, prerelease, missing and below-minimum versions and registry failures rejected'
