# Go release binary container packaging

This packaging pattern builds release binaries once and puts the exact
GoReleaser executable in the runtime image. Routine CI keeps an independent
source build, so source compilation remains covered on every change.

## Release flow

1. GoReleaser builds the standalone Linux AMD64 and ARM64 binaries and publishes
   their archives with a SHA-256 `checksums.txt`.
2. The image job downloads the AMD64 archive from the authoritative release
   server. It verifies the release tag resolves to the workflow's commit, the
   archive against that release's checksum file, and the executable's embedded
   VCS revision before staging it in `container-binary/`.
3. The Dockerfile's `release-binary` stage accepts the extracted executable.
   Build with `--target release-image`; this selects the packaged binary and
   does not run the source compiler stage.
4. The final stage copies the binary into a minimal runtime pinned by digest,
   assigns its numeric nonroot owner, and includes required runtime data such as
   the CA store and writable application directories.
5. Before publication, create a stopped container, copy its executable out, and
   compare SHA-256 with `container-binary/6paster`. Then run the runtime
   regression test and publish the same image digest to each registry.

`scripts/fetch-release-binary.sh` verifies and stages the release archive.
`scripts/verify-container-binary.sh` checks the executable in the image.
Both scripts are small enough to adapt to repositories with different binary
names, archive layouts, or release APIs.

## Why image publication stays independently retryable

GoReleaser's native `dockers_v2` can package its built binaries, publish to
multiple image names, and apply templated tags. That fits when image publication
belongs in the same GoReleaser publish run as the source release. Here the
source release, GitHub mirror release, and image publication are separate
Gitea Actions jobs. Keeping the image job separate lets an operator retry just
image build/publication after a registry outage without rerunning release
compilation or touching already-published release assets. Native `dockers_v2`
runs in GoReleaser's publish phase, so skipping or retrying that phase does not
provide the same independently retryable job boundary. Dual registry
destinations alone are not a reason for custom packaging: GoReleaser supports
multiple image names. The fetch and image identity checks bridge the separate
job to the authoritative GoReleaser archive.

## Routine CI and local builds

The default Dockerfile source is `source-binary`. A normal `docker build` or
local Compose build compiles from the checked-out source, then uses the same
runtime stage. CI also runs `go build ./...` independently of the container
build. Keep the compiler stage and its Go version pinned even though release
packaging skips it.

For another Go repository, adapt the builder image and module paths, GoReleaser
archive name, extracted executable path, and runtime writable paths. Keep
release archive verification and the final image hash comparison; those checks
prove the container contains the published binary rather than a second build.
