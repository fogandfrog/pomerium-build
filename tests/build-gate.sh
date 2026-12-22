#!/usr/bin/env bash
set -euo pipefail
gate="$PWD/scripts/build-gate"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir reports
export IMAGE_TAG=v0.34.4-build.1 GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary"

expect() {
  local expected=$1
  shift
  : > output
  : > summary
  if "$gate" "$@" > log 2>&1; then
    grep -Fxq "gate=$expected" output
    if [[ $expected == deferred ]]; then
      grep -q '^::warning::' log
      grep -q "$IMAGE_TAG" summary
    else
      test ! -s summary
    fi
  else
    test "$expected" = error
    test ! -s output
  fi
}

expect pass image pass
expect deferred image fail
expect error image ''
expect error image unexpected

echo 0 > reports/npm.status
echo '{"auditReportVersion":2,"metadata":{"vulnerabilities":{"critical":0}},"vulnerabilities":{"other":{"severity":"moderate"}}}' > reports/npm.json
expect pass npm
echo 1 > reports/npm.status
expect error npm
echo '{"error":{"code":"EAI_AGAIN"}}' > reports/npm.json
expect error npm
echo '{"auditReportVersion":2,"metadata":{"vulnerabilities":{"critical":1}},"vulnerabilities":{"vite":{"name":"vite","severity":"critical"}}}' > reports/npm.json
expect deferred npm
grep -q 'vite' summary
echo 0 > reports/npm.status
expect error npm

# Simulate the scanner's dedicated finding status and unrelated process errors.
trivy() {
  [[ " $* " == *" --exit-code 42 "* ]] || return 2
  return "$TRIVY_STATUS"
}
export -f trivy
export TRIVY_STATUS=0
expect error trivy reports/source.json fs upstream
echo '{"SchemaVersion":2,"ArtifactName":"upstream"}' > reports/source.json
expect pass trivy reports/source.json fs upstream
TRIVY_STATUS=42
expect error trivy reports/source.json fs upstream
echo '{"SchemaVersion":2,"ArtifactName":"upstream","Results":[{"Vulnerabilities":[{"PkgName":"vite","Severity":"CRITICAL","VulnerabilityID":"CVE-test"}]}]}' > reports/source.json
expect deferred trivy reports/source.json fs upstream
grep -q 'CVE-test' summary
TRIVY_STATUS=0
expect error trivy reports/source.json fs upstream
TRIVY_STATUS=1
expect error trivy reports/source.json fs upstream
