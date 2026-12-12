# syntax=docker/dockerfile:1
FROM golang:1.27.4-alpine AS build
WORKDIR /src
# Download dependencies in a separate layer so source-only changes reuse it.
COPY go.mod go.sum ./
RUN go mod download
COPY . .
# modernc SQLite is pure Go, so the release binary does not need libc or CGO.
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/6paster ./cmd/6paster

# Public CA bundle for outbound TLS (MySQL tls_mode required/preferred). It is
# installed in the build stage so the runtime image needs no package manager.
RUN apk add --no-cache ca-certificates \
    && mkdir -p /rootfs/var/lib/6paster

FROM scratch
# Only the binary, the CA bundle at Go's default path, and the SQLite data
# directory (owned by the runtime user so new named volumes inherit access).
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=build --chown=65532:65532 /rootfs/var/lib/6paster /var/lib/6paster
COPY --from=build /out/6paster /usr/local/bin/6paster
# Numeric IDs: scratch has no passwd database and none is needed.
USER 65532:65532
# EXPOSE is metadata only. Production should publish only the reverse proxy.
EXPOSE 8080
# No shell or wget in the image; the binary probes its own /health endpoint.
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
    CMD ["/usr/local/bin/6paster", "healthcheck"]
CMD ["6paster", "serve"]
