# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

# Routine CI and local Compose builds compile from source. Release builds target
# release-image, which copies the executable staged from the GoReleaser archive.
# renovate: datasource=docker depName=golang
FROM golang:1.27.5-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS source-binary
ARG VERSION=dev
ARG REVISION=unknown
ARG CREATED=unknown
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath \
    -ldflags="-s -w -X github.com/HextetSystems/6paster-go/internal/version.Version=${VERSION} -X github.com/HextetSystems/6paster-go/internal/version.Commit=${REVISION} -X github.com/HextetSystems/6paster-go/internal/version.Date=${CREATED}" \
    -o /out/6paster ./cmd/6paster

FROM scratch AS release-binary
COPY container-binary/6paster /out/6paster

# Distroless static provides the CA trust store and a nonroot account without
# a shell or package manager. The digest pins the runtime image contents.
# renovate: datasource=docker depName=gcr.io/distroless/static-debian13
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5 AS runtime-base
ARG VERSION=dev
ARG REVISION=unknown
ARG CREATED=unknown
LABEL org.opencontainers.image.title="6paster-go" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}" \
      org.opencontainers.image.created="${CREATED}"
COPY --chown=65532:65532 container-root/var/lib/6paster /var/lib/6paster
USER 65532:65532
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
    CMD ["/usr/local/bin/6paster", "healthcheck"]
CMD ["6paster", "serve"]

FROM runtime-base AS release-image
COPY --from=release-binary --chown=65532:65532 /out/6paster /usr/local/bin/6paster

# The default target keeps normal local and CI container builds independent of
# GoReleaser and compiles the checked-out source.
FROM runtime-base AS source-image
COPY --from=source-binary --chown=65532:65532 /out/6paster /usr/local/bin/6paster
