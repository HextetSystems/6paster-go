# Changelog

## 1.5.0 - 2026-12-12

### Changed

- The container image is now built `FROM scratch` (static binary, public CA
  bundle, and the SQLite data directory only). There is no shell, package
  manager, `wget`, or `curl` in the image, so `docker exec ... sh` no longer works.
- The image still runs as `USER 65532:65532` on port 8080 with unchanged
  `SIXPASTER_*` configuration, `/var/lib/6paster` data path, and database format.
- Compose files run migrations as a one-shot `migrate` service instead of
  `/bin/sh -c "6paster migrate && exec 6paster serve"`. Custom Compose files that
  override `command` with `/bin/sh` must be updated; see DOCKER.md.
- Recommended Compose settings now include `cap_drop: [ALL]`,
  `no-new-privileges`, and `read_only: true`.

### Added

- `6paster healthcheck` subcommand, used by the image `HEALTHCHECK`. It probes
  the configured listen address's `/health` endpoint without a shell.
- `scripts/container-test.sh` container runtime regression test, run in the
  GitHub and Gitea CI workflows: identity, capabilities, read-only rootfs,
  IPv4/IPv6 HTTP, paste persistence across restart and recreation.
- Documentation of writable paths, private CA trust (`SSL_CERT_DIR`), and the
  upgrade procedure.

### Notes

- Rootless Docker compatibility is by design but not yet verified on a rootless
  daemon.
