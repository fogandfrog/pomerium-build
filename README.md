# Pomerium Build

[![Build](https://github.com/fogandfrog/pomerium-build/actions/workflows/build.yaml/badge.svg)](https://github.com/fogandfrog/pomerium-build/actions/workflows/build.yaml)
[![Checks](https://github.com/fogandfrog/pomerium-build/actions/workflows/checks.yaml/badge.svg)](https://github.com/fogandfrog/pomerium-build/actions/workflows/checks.yaml)
[![Security scan](https://github.com/fogandfrog/pomerium-build/actions/workflows/scan.yaml/badge.svg)](https://github.com/fogandfrog/pomerium-build/actions/workflows/scan.yaml)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![GHCR](https://img.shields.io/badge/GHCR-fogandfrog%2Fpomerium-blue)](https://github.com/orgs/fogandfrog/packages/container/package/pomerium)
[![Upstream release](https://img.shields.io/github/v/release/pomerium/pomerium?label=upstream)](https://github.com/pomerium/pomerium/releases)

Independent Apache-licensed builds of [Pomerium Core](https://github.com/pomerium/pomerium), published as **`ghcr.io/fogandfrog/pomerium`** for reuse across projects. Maintained by [Fog&Frog](https://www.fogandfrog.com/). This project is not affiliated with or endorsed by Pomerium, Inc.

## Why this exists

Pomerium is useful infrastructure, and we want to keep using the upstream project across several applications without maintaining a separate build pipeline for every deployment. In November 2026, Pomerium [changed the license of its official builds](https://www.pomerium.com/blog/we-are-changing-how-we-license-pomerium-builds), while retaining Apache-2.0 for its source code. Official builds also gained usage reporting.

This repository provides an inspectable source build with usage reporting disabled, explicit dependency/license checks, vulnerability reports and a shared public container image. Applications keep their own routing, identity-provider configuration and secrets. This is a build repository rather than a full source fork: each build checks out an exact upstream commit and applies the small, documented packaging changes here.

## Use the image

The image is public and can be pulled from GHCR without credentials. The initial supported platform is **Linux amd64**.

```yaml
containers:
  - name: pomerium
    image: ghcr.io/fogandfrog/pomerium:v0.34.3-build.2
    args: ["--config", "/pomerium/config.yaml"]
```

Supply your own configuration and secrets using normal Pomerium deployment practices. The image contains no application-specific routes, domains, credentials or deployment automation. Its default entrypoint is `/bin/pomerium`.

Versions use `<upstream-version>-build.<packaging-revision>`, for example `v0.34.2-build.1`. Start the packaging revision at `1` for each new upstream version and increment it for packaging-only rebuilds of that version. A newer release built by the daily schedule before it is pinned always starts at `build.1`. These revision tags are write-once. Pin production deployments to the **manifest digest** recorded in the successful build's summary, rather than to the `latest` convenience tag. Publishing a new image never deploys it to a cluster.

## Envoy admin connection cleanup

Pomerium v0.34.2 includes the Envoy admin client cleanup from [upstream PR #7028](https://github.com/pomerium/pomerium/pull/7028). The default source now uses that release without a local backport. The earlier v0.34.1-build.4 supplied the fix temporarily. Without the cleanup, Go 1.27 retains an idle admin connection from the readiness check's newly allocated HTTP transport every 30 seconds. Over several days, the accumulated connections consume enough container memory to activate Envoy's overload protection. At 95% of the memory limit, Envoy stops accepting public connections while its readiness endpoint continues reporting healthy; the kernel does not OOM-kill the container because it remains below its hard limit.

Upstream explicitly closes idle connections after readiness, dynamic extension status and drain requests. The build retains the regression test against the actual readiness implementation with a chunked Envoy-style response, requiring all connections to close after repeated checks. The temporary patch and ancestry gate have been removed; source preparation preserves upstream's implementation. [Issue #10](https://github.com/fogandfrog/pomerium-build/issues/10) tracks replacing the backported image in active deployments.

The 2026-11-23 Aritas incident confirmed 18,200 retained admin connections after six days, 95.76% cgroup memory saturation, active `stop_accepting_connections`, and zero cgroup OOM events. Restarting Pomerium restored the login redirect and reduced reported memory from 939 MiB to 61 MiB. Restarting is temporary recovery; use an image containing the connection cleanup to prevent recurrence. Keep HTTP serving-listener liveness and readiness probes when upgrading.

## go-jose session token fix

Pomerium v0.34.2 and v0.34.3 require go-jose v3.0.5, which validates an RSA private key embedded in a token header before the token's signature is checked ([CVE-2026-116587](https://www.openadvisories.org/vuln/CVE-2026-116587), denial of service). Pomerium parses session tokens this way before authentication. go-jose merged a v3 fix in [go-jose#314](https://github.com/go-jose/go-jose/pull/314) without releasing it, so since v0.34.2-build.3 source preparation pins that exact commit in `go.mod` and `go.sum`. JWKs with RSA keys larger than 4096 bits are now rejected by go-jose v3.

Preparation decides from the go-jose version in the selected source. It patches v3.0.5, leaves the source alone once Pomerium no longer requires v3, and stops for review on any other v3 version. A regression test checks Pomerium's session decoder in every build, whichever go-jose version it uses. Pomerium `main` moved to go-jose v4 in [pomerium#6969](https://github.com/pomerium/pomerium/pull/6969); remove the patch when a release includes it, and keep the test.

**The pin does not fix two MEDIUM findings, although scanners stop reporting them** because their advisories cover only v3 versions up to 3.0.5:

- [CVE-2026-116585](https://www.openadvisories.org/vuln/CVE-2026-116585), a panic when decrypting CBC-HMAC content. Pomerium's own v0.34.2 code does not decrypt JWEs with go-jose.
- [CVE-2026-116586](https://www.openadvisories.org/vuln/CVE-2026-116586), a crash on deeply nested JSON. Pomerium limits request headers to 128 KiB, which we estimate is too small to exhaust the Go stack; this has not been tested.

## Build, tests and security

The [Build workflow](.github/workflows/build.yaml) checks source identity and licensing, audits source dependencies before execution, builds custom Envoy, the UI and Core from source, and runs upstream version/analytics tests plus our no-reporting regression test. It verifies the Core license and the source-built Envoy license stamp, scans the final image without exclusions, confirms Go runtime/dependency detection and generates a CycloneDX SBOM. All third-party Actions are pinned to commit hashes.

The vulnerability gate blocks CISA KEV matches, EPSS scores of at least 0.10, and fixable HIGH/CRITICAL findings. Unfixed findings below those exploitation thresholds remain visible in the report. Trivy's Go inventory does not establish complete coverage of the C++ executable embedded in Core. Envoy advisories require separate review.

When a source, UI or image audit blocks publication, Build finishes with a warning and records the reason in the job summary. The published Pomerium tags stay unchanged. The next daily run checks the latest stable release again. Scanner errors, build failures and failed tests still fail Build. The separate weekly Security scan continues to fail on blocking findings in the published `latest` image.

Each build retains its version/license output, raw and enriched vulnerability reports, SBOM and published digest in the `pomerium-build-evidence` Actions artifact. Envoy module/origin metadata, evaluated Bazel dependencies and its license check are retained separately in `envoy-build-evidence`. Dependency license and notice files available in the source trees are bundled under `/usr/share/licenses/pomerium-build` in the image; upstream Core's license also remains at `/pomerium/LICENSE`.

## Go toolchain

The Go image is not pinned in this repository. Each build selects it for the Pomerium source it builds: the official `golang:<version>-bookworm` image for the newest patch release of the Go minor version declared by the `go` line in upstream's `go.work`. That line is only a minimum, and the newest patch carries the standard library's security fixes, which the vulnerability gate would otherwise block on. [`scripts/select-go-image`](scripts/select-go-image) reads the supported releases from go.dev and resolves the tag to its digest. The Envoy job selects the image once, and the Core build uses the same digest. Both build summaries and evidence artifacts record it. Go steps run with `GOTOOLCHAIN=local`, so Go never downloads a different toolchain.

Selection never moves to another Go minor version. It stops for review when the source declares a minor version go.dev no longer supports, a prerelease, or no `go` line. It also stops when no image at or above that line is published. Docker Hub can publish an image hours after a Go release; until then, the previous patch is used if it meets the minimum. The image digest is chosen at build time, not reviewed in a commit. The build stage also runs `apt-get upgrade` at build time, so a pinned digest never fixed its Debian packages either.

## Automatic upstream release checks

A scheduled workflow runs **daily at 09:17 UTC**. It resolves the latest non-draft, non-prerelease Pomerium release to a commit, checks whether its packaging revision already exists, and builds/publishes only a new revision. It does not rebuild or overwrite an existing tag. Security rescanning runs daily at 09:41 UTC.

Automatic publication is conditional on the same licensing, compatibility, tests and vulnerability gates as a manual build. In particular, a release that changes the source license or uses an unsupported dependency declaration stops for maintenance review. The workflow will not silently substitute an old runtime for a new one or distribute a newly restricted binary. A stopped build is visible in Actions; it is not a successful upgrade.

To run manually, select **Build → Run workflow** on `main`, then choose `pinned` for the reviewed default or `latest` for the latest stable release. `config/source.env` records the default source and its packaging revision. Increment `BUILD_REVISION` to publish packaging changes for the pinned upstream version; to change the packaging of a newer release, pin it first. Changes to the build pipeline go through a PR and static/behavioral checks.

## Telemetry defaults

Core is compiled with `officialBuild=0`, selecting its open-source license type. Upstream's usage reporter returns without sending for that type; our regression test exercises its send path even when the product-analytics flag is enabled. The image also defaults to:

```text
RUNTIME_FLAGS={"product_analytics":false,"routes_portal":false}
OTEL_TRACES_EXPORTER=none
DO_NOT_TRACK=1
```

The first two settings explicitly disable product analytics/the routes portal and trace export. `DO_NOT_TRACK` is an additional convention for versions supporting it; the no-reporting guarantee for the reviewed version does not depend on that variable. No Pomerium Zero or Enterprise Console connection is configured. Local logs and metrics remain available. Identity-provider and other application-required connections still occur normally.

## Envoy built from source

Core's default helper downloads a prebuilt custom Envoy binary. We bypass that download and compile the exact `pomerium/envoy-custom` source selected by the chosen Core release. Its source is Apache-2.0; our build explicitly selects the upstream `Apache-2.0` license stamp. No restricted official binary is used and no license marker is removed or rewritten. The older Apache-distributed binary used in `build.1` is no longer needed for new builds.

Version resolution uses Go's selected module graph and checksum-verified download metadata, including the full Git origin commit. It supports stable tags, pseudo-versions, and same-module version replacements without parsing version strings or depending on `go.mod` line layout. Local/foreign replacements, workspace modules outside the checkout, missing origin/checksums and inconsistent metadata fail closed. The module declaration and checksums remain unchanged.

Bazel evaluates custom Envoy's dependency declarations itself. Its structured query output records the exact upstream Envoy archive commit and SHA-256, so comments, variable names, whitespace and splitting declarations into `.bzl` files do not affect detection. A new repository rule, Bzlmod migration, unpinned archive or unrecognized URL stops for review. This is deliberately strict about changed semantics while tolerating formatting and layout changes.

The reusable [Envoy workflow](.github/workflows/envoy.yaml) compiles the normal dynamic-extension-capable `envoy.stripped` target, with the custom extensions selected upstream. Its intermediate image uses the same public package with an `envoy-<full-commit>-build.<revision>` tag. It contains the executable, dependency metadata and available license/notice files, and is a build input rather than a runnable service image. Unchanged custom Envoy commits reuse that immutable image, verified by digest, revision and license metadata. Increment `ENVOY_BUILD_REVISION` when changing Envoy build flags or packaging.

Core embeds that digest-pinned executable with a SHA-256 lockfile generated using upstream's own lockfile type and version calculation. The generator checks the ELF license stamp; the final version check must report `Apache-2.0` for Envoy. The C++ compilation is substantially heavier than Core's Go build, so the first build of an Envoy revision can take several hours on a hosted runner. Build or resource failures prevent publication of a new Core image.

## License

The build code in this repository is [Apache-2.0](LICENSE). Pomerium Core, custom Envoy and upstream Envoy retain their source licenses; dependencies retain their respective licenses and attribution requirements. See [NOTICE](NOTICE). Apache-2.0 grants no rights to Pomerium trademarks. These images are independent builds, not official Pomerium releases.
