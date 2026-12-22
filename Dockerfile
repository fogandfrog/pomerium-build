# syntax=docker/dockerfile:1
# The workflow supplies a verified digest. Without it, the required Envoy COPY
# fails against scratch rather than downloading an unreviewed fallback image.
ARG ENVOY_IMAGE=scratch
# The workflow also supplies the digest-pinned Go image selected for the source
# (scripts/select-go-image). Without it the build stage has no toolchain.
ARG GO_IMAGE=scratch
FROM ${ENVOY_IMAGE} AS envoy
# Source is checked out separately at the resolved upstream commit. No official
# Pomerium Core binary/image is used. Retain upstream build metadata for Trivy.
FROM node:24.22.2-bookworm@sha256:8fa96264f302f58bbb13aa7339c541547b56975766ce956c875da149452a3e40 AS ui-deps
WORKDIR /build/ui
COPY ui/package.json ui/package-lock.json ./
RUN npm ci --ignore-scripts
# Export the audit separately so Actions can distinguish findings from tool failures.
RUN status=0; npm audit --audit-level=critical --json > /npm.json || status=$?; \
    echo "$status" > /npm.status

FROM scratch AS npm-report
COPY --from=ui-deps /npm.json /npm.status /

FROM ui-deps AS ui
RUN test "$(cat /npm.status)" = 0
COPY ui/ ./
RUN --network=none npm run build
RUN mkdir -p /notices && find node_modules -type f \
    \( -iname '*license*' -o -iname '*licence*' -o -iname '*notice*' -o -iname 'copying*' -o -iname 'copyright*' -o -iname 'ofl*' -o -name package.json \) \
    -exec cp --parents '{}' /notices/ \;

FROM ${GO_IMAGE} AS build
WORKDIR /build
RUN apt-get update && apt-get upgrade -y --with-new-pkgs \
    && apt-get install -y --no-install-recommends zip && rm -rf /var/lib/apt/lists/*
COPY . .
COPY --from=ui /build/ui/dist ./ui/dist
RUN go mod download && go mod verify
COPY --from=envoy /envoy ./pkg/envoy/files/envoy-linux-amd64
COPY --from=envoy /licenses ./build-notices/envoy
ARG ENVOY_COMMIT
ARG ENVOY_TIMESTAMP
# Use upstream's typed lockfile and version calculation. Never download an
# official Envoy binary, replace a dependency, or alter a license stamp.
RUN --network=none go run -mod=readonly ./independent-build/embed-envoy \
    pkg/envoy/files/envoy-linux-amd64 "$ENVOY_COMMIT" "$ENVOY_TIMESTAMP"
RUN --network=none go test ./internal/version ./internal/analytics ./internal/encoding/jws ./pkg/envoy/files
RUN --network=none go test ./pkg/envoy -run '^TestIndependentAdminConnectionsReleased$' -count=1
ARG POMERIUM_VERSION
ARG POMERIUM_COMMIT
RUN --network=none CGO_ENABLED=0 go build -mod=readonly \
    -ldflags="-s -w -X github.com/pomerium/pomerium/internal/version.Version=${POMERIUM_VERSION} -X github.com/pomerium/pomerium/internal/version.GitCommit=${POMERIUM_COMMIT} -X github.com/pomerium/pomerium/internal/version.officialBuild=0" \
    -o /out/pomerium ./cmd/pomerium
RUN touch /out/config.yaml
COPY --from=ui /notices /out/notices/npm
RUN mkdir -p /out/notices/go /out/notices/runtime \
    && cp LICENSE /out/notices/POMERIUM-LICENSE \
    && cp -a build-notices/. /out/notices/ \
    && cp /usr/local/go/LICENSE /out/notices/runtime/GO-LICENSE \
    && cd /go/pkg/mod && find . -type f \
    \( -iname '*license*' -o -iname '*licence*' -o -iname '*notice*' -o -iname 'copying*' -o -iname 'copyright*' -o -name AUTHORS -o -name PATENTS \) \
    -exec cp --parents '{}' /out/notices/go/ \;

FROM gcr.io/distroless/base-nossl-debian13:latest@sha256:aab9cf53da97798026be648b5437aedac7ea65ef03cdc43b2a5f362e07f4f603
ENV AUTOCERT_DIR=/data/autocert \
    OTEL_TRACES_EXPORTER=none \
    DO_NOT_TRACK=1 \
    RUNTIME_FLAGS='{"product_analytics":false,"routes_portal":false}'
WORKDIR /pomerium
COPY --from=build /out/pomerium /bin/pomerium
COPY --from=build /out/config.yaml /pomerium/config.yaml
COPY --from=build /build/LICENSE /pomerium/LICENSE
COPY --from=build /out/notices /usr/share/licenses/pomerium-build
ENTRYPOINT ["/bin/pomerium"]
CMD ["--config", "/pomerium/config.yaml"]
