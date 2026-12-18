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

## Recover image publication without rebuilding release binaries

Use this when GoReleaser has already published the release assets but the
image job failed. Build from the stable tag's source context and fetch the
already-published AMD64 archive. If that tag predates a fetcher fix, substitute
the corrected fetcher from `main` in the temporary context; leave the tag and
its source tree untouched.

For this repository, the tested v1.5.1 recovery was:

```sh
TAG=v1.5.1
git fetch --tags gitea
git fetch gitea main
COMMIT="$(git ls-remote gitea "refs/tags/$TAG^{}" | awk '{print $1}')"
test "$COMMIT" = "$(git rev-parse "$TAG^{commit}")"
context="$(mktemp -d /tmp/6paster-image-recovery.XXXXXX)"
git archive "$TAG" | tar -x -C "$context"
git show FETCH_HEAD:scripts/fetch-release-binary.sh > "$context/scripts/fetch-release-binary.sh"

TAG="$TAG" COMMIT="$COMMIT" \
  GITEA_API=https://git.hextet.net/api/v1 \
  GITEA_REPO=6paster/6paster-go \
  "$context/scripts/fetch-release-binary.sh" "$context/container-binary"

DOCKER_BUILDKIT=1 docker buildx build --load --platform linux/amd64 \
  --target release-image \
  --build-arg "VERSION=$TAG" \
  --build-arg "REVISION=$COMMIT" \
  --build-arg "CREATED=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --label org.opencontainers.image.source=https://git.hextet.net/6paster/6paster-go \
  --tag 6paster-go:release "$context"

scripts/verify-container-binary.sh 6paster-go:release "$context/container-binary/6paster"
scripts/container-test.sh 6paster-go:release
```

Authenticate using the existing CLI credentials. Set the matching registry
usernames in `GITEA_REGISTRY_USER` and `GHCR_USER`; do not print or copy tokens
into shell history:

```sh
gt auth token | docker login git.hextet.net \
  --username "$GITEA_REGISTRY_USER" --password-stdin
gh auth token | docker login ghcr.io \
  --username "$GHCR_USER" --password-stdin
```

Publish the immutable version tag to both registries first. Before promoting
aliases, require equal registry digests and verify that each published image
contains the release executable:

```sh
GITEA_IMAGE=git.hextet.net/6paster/6paster-go
GHCR_IMAGE=ghcr.io/hextetsystems/6paster-go
RELEASE_BINARY="$context/container-binary/6paster"
VERSION="${TAG#v}"

docker tag 6paster-go:release "$GITEA_IMAGE:$VERSION"
docker push "$GITEA_IMAGE:$VERSION"
docker tag 6paster-go:release "$GHCR_IMAGE:$VERSION"
docker push "$GHCR_IMAGE:$VERSION"

gitea_digest="$(docker buildx imagetools inspect "$GITEA_IMAGE:$VERSION" --format '{{.Manifest.Digest}}')"
ghcr_digest="$(docker buildx imagetools inspect "$GHCR_IMAGE:$VERSION" --format '{{.Manifest.Digest}}')"
test -n "$gitea_digest" && test "$gitea_digest" = "$ghcr_digest"
docker pull "$GITEA_IMAGE:$VERSION"
scripts/verify-container-binary.sh "$GITEA_IMAGE:$VERSION" "$RELEASE_BINARY"
docker pull "$GHCR_IMAGE:$VERSION"
scripts/verify-container-binary.sh "$GHCR_IMAGE:$VERSION" "$RELEASE_BINARY"
```

Only after those checks pass, promote aliases with the release workflow's
highest-stable-tag safeguards. Fetch tags from `gitea`; promote `X.Y`, `X`, and
`latest` only when this release is the highest stable tag in the corresponding
minor, major, or repository-wide version line. Check the alias digests against
the immutable version digest after pushing. This two-phase sequence lets image
publication recover without rerunning GoReleaser or changing release assets.

The promotion calculation mirrors the workflow:

```sh
git fetch --tags gitea
stable="$(git tag --list 'v*' | grep -E '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$')"
highest() { printf '%s\n' "$stable" | grep -E "$1" | sort -V | tail -n1; }
major="${VERSION%%.*}"
rest="${VERSION#*.}"
minor="${rest%%.*}"
aliases=()
[ "$(highest "^v$major\\.$minor\\.")" = "$TAG" ] && aliases+=("$major.$minor")
[ "$(highest "^v$major\\.")" = "$TAG" ] && aliases+=("$major")
[ "$(highest '.')" = "$TAG" ] && aliases+=(latest)

for image in "$GITEA_IMAGE" "$GHCR_IMAGE"; do
  for alias in "${aliases[@]}"; do
    docker tag 6paster-go:release "$image:$alias"
    docker push "$image:$alias"
  done
done

for image in "$GITEA_IMAGE" "$GHCR_IMAGE"; do
  version_digest="$(docker buildx imagetools inspect "$image:$VERSION" --format '{{.Manifest.Digest}}')"
  for alias in "${aliases[@]}"; do
    alias_digest="$(docker buildx imagetools inspect "$image:$alias" --format '{{.Manifest.Digest}}')"
    test "$alias_digest" = "$version_digest"
  done
done
```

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
