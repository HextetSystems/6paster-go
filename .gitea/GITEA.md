# Gitea Actions

Gitea (`6paster/6paster-go`) is authoritative for source, CI, releases, and
container packaging. GitHub (`HextetSystems/6paster-go`) is a passive mirror and
public distribution endpoint. It has no Actions or Dependabot configuration;
Gitea's release workflow publishes the GitHub release and GHCR image.

## Runner and CI

Enable repository Actions and provide a `debian-13` runner with permission to
install Debian packages, a Docker daemon, MySQL service containers, and access
to download pinned GitHub Actions, Go 1.27.5, and GoReleaser. On amd64, the
runner must expose x86-64-v2 CPU features to containers; MySQL 8.4 exits before
the workflow starts without them. CI runs
format/module checks, build, race tests (including optional MySQL integration
tests against the service database), vet, pinned govulncheck, both release
regression suites, GoReleaser validation, and an AMD64-only image build and
runtime test. The CI job timeout is 20 minutes. Gitea 1.26 or later supports
the configured concurrency cancellation.

The standalone MySQL integration test runs only when `TEST_MYSQL_DSN` is set.
Its configured CI database is disposable; the test may drop and recreate its
service tables.

## Releases

Push a `vMAJOR.MINOR.PATCH[-prerelease]` tag whose commit is reachable from
`main`. The release workflow validates the tag, selects the previous stable
tag for stable changelog generation, runs validation, and GoReleaser publishes
the Gitea release. Release archives contain Linux AMD64 and ARM64 binaries and
`checksums.txt` uses SHA-256. The workflow then verifies and copies the exact
release assets to a draft GitHub release before publishing it. For the
`linux/amd64` container, a separate job downloads and checksum-verifies the
GoReleaser AMD64 archive, packages that executable in the digest-pinned
Distroless runtime, verifies its SHA-256 against the archive, runs the
container smoke test, and pushes the image to both the Gitea registry and
`ghcr.io/hextetsystems/6paster-go`. It does not compile the release executable
again. Routine CI still compiles from source independently.

Every image release gets `X.Y.Z`; a stable release also gets `X.Y`, `X`, and
`latest` only if it is the highest stable release in that minor line, major
line, or overall. Prereleases get only `X.Y.Z`. Both registries use the same
tags. Re-running an older release cannot move aliases backward.

The release never writes to a branch. GitHub publication verifies the Gitea
asset checksums, uploaded GitHub asset names and hashes, and any existing GitHub
tag's target commit. It resumes an existing draft and safely verifies an already
published matching release. Image publication after a failed job can be retried
without changing the release assets; image rebuilds may not be byte-identical.

## Secrets and repository configuration

Configure these Gitea Actions secrets:

| Secret | Purpose |
| --- | --- |
| `GITEA_TOKEN` | Built-in job token with release write access. |
| `REGISTRY_USERNAME`, `REGISTRY_TOKEN` | Gitea registry account and package-write token. |
| `GH_RELEASE_TOKEN` | GitHub token with `Contents: write` on `HextetSystems/6paster-go`. |
| `GHCR_USERNAME`, `GHCR_TOKEN` | GitHub account and package-write token for `ghcr.io/hextetsystems/6paster-go`. |

Gitea must allow `.tar.gz` and `.txt` release attachments. The workflow assumes
the GitHub mirror and GHCR package already exist and that the credentials can
publish to them. Restrict release tag creation and protect `main` in Gitea.

Renovate is managed by a separately operated instance and reads
`renovate.json`. It updates Go modules, the Go directive and pinned Docker
builder together, workflow actions, GoReleaser, and govulncheck. No Renovate
credentials or service configuration are stored here.
