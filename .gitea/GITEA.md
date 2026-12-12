# Gitea Actions

CI runs on branch pushes and pull requests, checking formatting, modules, tests
(including MySQL integration tests), vet, the GoReleaser configuration, and the
container build and runtime test (`scripts/container-test.sh`, which needs
only the Docker CLI and socket, and pulls a pinned `curlimages/curl` probe image). A `v*` tag validates the tagged commit, publishes a Gitea
release with Linux amd64 and arm64 archives and checksums, and then publishes a
multi-platform image to the Gitea container registry. New CI runs cancel earlier
runs for the same branch or pull request; this requires Gitea 1.26 or later.

Enable repository Actions and provide a `debian-13` runner with permission to
install Debian packages and access to a Docker daemon. The runner must support
MySQL service containers, download the pinned GitHub actions and the Go version
specified in go.mod, and provide enough resources for race tests and image builds.
The container jobs install the Docker CLI; the release job sets up Buildx and
QEMU.

On amd64, the runner must expose the x86-64-v2 CPU features to its containers:
the MySQL 8.4 service image requires them. If the runner is a virtual machine,
configure a compatible virtual CPU model (or host CPU passthrough) and restart
the VM. Without those features the service exits with `Fatal glibc error: CPU
does not support x86-64-v2` before any workflow step runs. Both CI and release
validation use this service.

The release job uses the built-in `GITEA_TOKEN`, whose effective permissions
must allow writing releases. Gitea's job token cannot publish container packages,
so configure these organization or repository Actions secrets:

- `REGISTRY_USERNAME`: an account allowed to publish packages for the repository owner.
- `REGISTRY_TOKEN`: that account's personal access token with package write permission.

The image is published as `<Gitea host>/<owner>/<repository>`, with semantic
version tags and `latest` for stable releases. Gitea must permit `.tar.gz` and
`.txt` release attachments for the archives and checksums.

GitHub Dependabot's configuration is GitHub-specific. Gitea dependency update
pull requests require a separately configured service such as Renovate.
