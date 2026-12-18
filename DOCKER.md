# Docker

The repository includes a multi-stage production `Dockerfile`, Compose files
for local SQLite/MySQL use, and production examples under `deploy/`. For
application configuration and proxy security, see
[INSTALL.md](INSTALL.md#reverse-proxies-and-url-prefix).

## Build and run locally

Build the image:

```sh
docker build -t 6paster-go .
```

Run a local SQLite stack:

```sh
docker compose --profile sqlite up --build
```

Or use MySQL:

```sh
docker compose --profile mysql up --build
```

Both profiles listen on <http://localhost:8080>, run a one-shot migration
service before serving, and persist database data in named volumes. Stop a profile with
`docker compose --profile PROFILE down`. Add `--volumes` only to delete its
database data. The sample `deploy/config.*.yaml` files are for local use; the
MySQL sample uses development credentials.

## Production deployment

[`deploy/compose.yaml`](deploy/compose.yaml) runs the published GHCR image with
SQLite persistence and binds the app to `127.0.0.1:8080` for a host-level TLS
proxy:

```sh
cp deploy/.env.example deploy/.env
cd deploy
# Set SIXPASTER_SERVER_PUBLIC_URL in .env.
docker compose pull
docker compose up -d
```

The sample proxy configurations are [`apache.conf`](deploy/apache.conf),
[`nginx.conf`](deploy/nginx.conf), and [`Caddyfile`](deploy/Caddyfile). Replace
`paste.example.com` and configure certificates for Apache or Nginx; Caddy
obtains certificates automatically.

Set `SIXPASTER_SERVER_TRUSTED_PROXIES` to the Compose network gateway CIDR so
the app accepts proxy headers and rate-limits the originating client. Find the
gateway with:

```sh
docker network inspect deploy_default
```

Set the value to `<gateway>/32` in `deploy/.env` and recreate the service with
`docker compose up -d`. The proxy must replace forwarded scheme and client
address headers. Keep the application port private; see
[INSTALL.md](INSTALL.md#reverse-proxies-and-url-prefix).

[`compose.ghcr.yaml`](compose.ghcr.yaml) is a root-level alternative. Create
`.env` from `.env.example`, set `SIXPASTER_SERVER_PUBLIC_URL`, then run:

```sh
docker compose -f compose.ghcr.yaml pull
docker compose -f compose.ghcr.yaml up -d
```

Both production files use SQLite by default. The image accepts `SIXPASTER_*`
environment variables or an optional YAML file; environment variables override
YAML values. The application does not migrate on startup, so the Compose files
run `6paster migrate` in a one-shot `migrate` service that must exit
successfully before `paster` starts. Migrations are safe to rerun.

## Security model

The image uses a digest-pinned Distroless static runtime. It contains the
`6paster` executable, the public CA bundle supplied by the base image, and an
empty `/var/lib/6paster` directory owned by UID/GID 65532. It has no shell,
package manager, `wget`, or `curl`, so `docker exec ... sh` does not work. Use
`docker logs`, or a separate debug container sharing the network or volume,
for troubleshooting.

**Configured by the image** (applies to any runtime, including plain
`docker run`):

- `USER 65532:65532` (numeric UID/GID, matching the base image's nonroot user).
- Listens on unprivileged port 8080 (`SIXPASTER_SERVER_LISTEN`, default
  `:8080`, which is dual-stack IPv4/IPv6).
- `HEALTHCHECK` runs `6paster healthcheck`, which requests
  `http://127.0.0.1:<port>/health` from the configured listen address and
  requires `200` with body `ok`. It needs no shell or HTTP client.

**Applied by the container runtime** (the Compose files set these; add them to
other launchers yourself):

```yaml
cap_drop: [ALL]
security_opt:
  - no-new-privileges:true
read_only: true
```

The application needs no Linux capabilities, no privilege escalation, and no
writable root filesystem. Do not use `privileged`, host networking, or extra
host mounts.

### Writable paths and storage permissions

- **SQLite:** `/var/lib/6paster` (database, `-wal` and `-shm` files) must be
  writable by UID/GID 65532. This is the only writable path; no `/tmp` tmpfs is
  needed for the supported queries.
- **MySQL:** nothing is writable; the container needs only the network.
- Docker named volumes inherit ownership from the image, so new volumes work
  without any setup. For a **bind mount**, prepare the host directory once:
  `install -d -o 65532 -g 65532 -m 0750 /srv/6paster`. Never use mode `0777`.
- Rootless Docker maps container UIDs through the daemon user's subordinate
  ID range, so a bind mount must be owned by the mapped host UID for container
  UID 65532 (the subuid base + 65532 - 1) rather than by 65532 itself. Named
  volumes avoid this.
- A directory the user cannot write fails fast with
  `unable to open database file`.

### Outbound TLS and extra CA certificates

The only outbound connection is to MySQL, and TLS is used only when
`database.mysql.tls_mode` is `preferred`, `required` (verified), or
`skip-verify`. The image carries a current public CA bundle at
`/etc/ssl/certs/ca-certificates.crt`, and certificate verification uses Go's
standard `crypto/x509` store. To trust a private CA, mount it read-only and
use a standard variable, with no rebuild and no root:

```yaml
    environment:
      SSL_CERT_DIR: /extra-ca
    volumes:
      - ./private-ca:/extra-ca:ro     # directory of PEM files
```

`SSL_CERT_DIR` adds to the built-in bundle, so public CAs stay trusted.
`SSL_CERT_FILE` replaces the default bundle file; use it only with a file that
already contains every CA you need. The image contains no organization-specific
CA certificates.

## Upgrading to 1.5.0

Earlier images already ran as UID/GID 65532 with `/var/lib/6paster` owned by
that user, so **existing named volumes and correctly prepared bind mounts need
no ownership or permission changes, and the database format is unchanged.**
Changes to apply:

1. Update custom Compose files: the image has no `/bin/sh`, so
   `command: ["/bin/sh", "-c", "6paster migrate && exec 6paster serve"]` no
   longer works. Run `6paster migrate` as a separate one-shot service (see
   `compose.ghcr.yaml`) or as `docker run --rm ... IMAGE 6paster migrate`, then
   start the server with the default command.
2. Replace any health check that uses `wget`/`curl` with the image's built-in
   one, or `["CMD", "/usr/local/bin/6paster", "healthcheck"]`.
3. Optionally add `cap_drop`, `no-new-privileges`, and `read_only` as shown above.
4. Back up the volume, pull the new tag, and `docker compose up -d`.

Rolling back to an earlier tag is possible; the on-disk format is unchanged.

## Validation status

Each CI run builds the image and runs `scripts/container-test.sh`, which runs
the image with all capabilities dropped, no-new-privileges, and a read-only root
filesystem on an isolated dual-stack network, and checks the process
UID/GID/capabilities, `/health` and paste create/retrieve over IPv4 and IPv6,
persistence across restart and recreation, and SIGTERM shutdown. Verified
manually: private CA trust for MySQL `required` TLS via read-only
`SSL_CERT_DIR` and `SSL_CERT_FILE` mounts, and upgrading from a v1.4.2 volume.

**Rootless Docker has not been verified.** The development host lacks the
rootless prerequisites (`newuidmap`/`newgidmap`, a user-space network helper),
and the host Docker installation was deliberately left unmodified. The image
has no root-only requirement, but only conventional-daemon runs were tested.
Treat rootless support as design-compatible, not tested.

## Image releases

The published images are `ghcr.io/hextetsystems/6paster-go` and the Gitea
container registry image for `6paster/6paster-go`. Both contain Linux AMD64
images only. Each release gets an `X.Y.Z` tag; stable releases also get `X.Y`,
`X`, and `latest` only when they are the highest stable release in that minor,
major, or overall line. Prereleases get only `X.Y.Z`. Pin an exact version in
production. Standalone release archives remain available for Linux AMD64 and
ARM64. Gitea CI is authoritative and publishes releases to Gitea and GitHub;
see [.gitea/GITEA.md](.gitea/GITEA.md) for setup and operator requirements.
