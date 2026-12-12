#!/usr/bin/env bash
# Container runtime regression test for the production image.
#
# Usage: scripts/container-test.sh IMAGE
#
# Runs IMAGE with the recommended hardening (cap_drop ALL, no-new-privileges,
# read-only root filesystem) on an isolated dual-stack bridge network, and
# checks identity, SQLite persistence, IPv4/IPv6 HTTP and restart behaviour.
# The image has no shell or HTTP client, so a separate probe container is used.
# Only the Docker CLI and socket are needed (no host networking or bind mounts).
set -euo pipefail

IMAGE=${1:?usage: $0 IMAGE}
PROBE_IMAGE=${PROBE_IMAGE:-curlimages/curl:8.24.0}
RUN_ID="paster-ct-$$-$RANDOM"
NET=$RUN_ID-net
VOL=$RUN_ID-data
APP=$RUN_ID-app
# Per-run IPv6 ULA subnet so concurrent CI jobs do not collide.
SUBNET6="fd$(printf '%02x' $((RANDOM % 256))):$(printf '%x' $((RANDOM % 65536))):$(printf '%x' $((RANDOM % 65536))):$(printf '%x' $((RANDOM % 65536)))::/64"

cleanup() {
	docker rm -f "$APP" >/dev/null 2>&1 || true
	docker network rm "$NET" >/dev/null 2>&1 || true
	docker volume rm "$VOL" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; docker logs "$APP" 2>&1 | tail -20 >&2 || true; exit 1; }
ok() { echo "ok: $*"; }

HARDEN=(--cap-drop ALL --security-opt no-new-privileges:true --read-only --network "$NET")
ENVS=(
	-e SIXPASTER_SERVER_PUBLIC_URL=http://paster.test
	-e SIXPASTER_SERVER_REQUIRE_HTTPS=false
	-e SIXPASTER_DATABASE_DRIVER=sqlite
	-e SIXPASTER_DATABASE_SQLITE_PATH=/var/lib/6paster/pastes.db
)
probe() { docker run --rm --network "$NET" "$PROBE_IMAGE" "$@"; }

start_app() {
	docker run -d --name "$APP" "${HARDEN[@]}" "${ENVS[@]}" -v "$VOL:/var/lib/6paster" \
		--health-interval 1s --health-start-period 0s --health-retries 30 "$IMAGE" >/dev/null
}

# Poll the image's own health check; fail explicitly on timeout.
wait_healthy() {
	local i status
	for i in $(seq 1 60); do
		status=$(docker inspect -f '{{.State.Health.Status}}' "$APP")
		[ "$status" = healthy ] && return 0
		[ "$(docker inspect -f '{{.State.Running}}' "$APP")" = true ] || fail "container exited while waiting for health"
		sleep 1
	done
	fail "timed out waiting for healthy (last status: $status)"
}

# Create a paste via the probe container and print the paste URL (path only).
create_paste() {
	local host=$1 body=$2 out
	out=$(probe -s -m 10 -o /dev/null -w '%{http_code} %{redirect_url}' -F "content=$body" -F ttl=3600 "http://$host:8080/")
	[ "${out%% *}" = 303 ] || fail "paste creation via $host returned: $out"
	echo "/p/${out##*/p/}"
}

expect_body() { # host path expected
	local got
	got=$(probe -s -m 10 -H 'Accept: text/plain' "http://$1:8080$2") || fail "GET $1$2 failed"
	case "$got" in *"$3"*) ;; *) fail "GET $1$2 did not contain '$3'; got: ${got:0:200}" ;; esac
}

docker network create --ipv6 --subnet "$SUBNET6" "$NET" >/dev/null || fail "cannot create dual-stack network"
docker volume create "$VOL" >/dev/null

# Image defaults, as configured (not runtime controls).
[ "$(docker image inspect -f '{{.Config.User}}' "$IMAGE")" = 65532:65532 ] || fail "image user is not 65532:65532"
ok "image default user is 65532:65532"

# Migrate (one-shot) under the hardened settings; first use of the named volume
# also proves a fresh volume is writable by the unprivileged user.
docker run --rm "${HARDEN[@]}" "${ENVS[@]}" -v "$VOL:/var/lib/6paster" "$IMAGE" 6paster migrate \
	|| fail "migrate failed under hardened settings"
ok "migrate under cap_drop ALL, no-new-privileges, read-only rootfs"

start_app
wait_healthy
ok "image health check (6paster healthcheck) reports healthy"

# Runtime identity of the actual process, read via a probe sharing its PID namespace.
status=$(docker run --rm --pid "container:$APP" "$PROBE_IMAGE" grep -E '^(Uid|Gid|CapEff|CapBnd|NoNewPrivs):' /proc/1/status)
echo "$status" | grep -qE '^Uid:[[:space:]]+65532[[:space:]]+65532[[:space:]]+65532[[:space:]]+65532$' || fail "process UID is not 65532: $status"
echo "$status" | grep -qE '^Gid:[[:space:]]+65532[[:space:]]+65532[[:space:]]+65532[[:space:]]+65532$' || fail "process GID is not 65532: $status"
echo "$status" | grep -qE '^CapEff:[[:space:]]+0+$' || fail "effective capabilities not empty: $status"
echo "$status" | grep -qE '^CapBnd:[[:space:]]+0+$' || fail "bounding capabilities not empty: $status"
echo "$status" | grep -qE '^NoNewPrivs:[[:space:]]+1$' || fail "no-new-privileges not set: $status"
[ "$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "$APP")" = true ] || fail "root filesystem is not read-only"
ok "process runs as 65532:65532 with no capabilities, no-new-privileges, read-only rootfs"

# HTTP over IPv4 and IPv6 on the isolated network.
ip4=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").IPAddress}}" "$APP")
ip6=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").GlobalIPv6Address}}" "$APP")
[ -n "$ip4" ] && [ -n "$ip6" ] || fail "container lacks IPv4 ($ip4) or IPv6 ($ip6) address"
[ "$(probe -s -m 5 "http://$ip4:8080/health")" = ok ] || fail "IPv4 /health did not return 'ok'"
[ "$(probe -s -m 5 "http://[$ip6]:8080/health")" = ok ] || fail "IPv6 /health did not return 'ok'"
ok "/health returns 'ok' over IPv4 ($ip4) and IPv6 ($ip6)"

# Paste create/retrieve over each family.
p4=$(create_paste "$ip4" "hello-ipv4-$RUN_ID")
expect_body "$ip4" "$p4" "hello-ipv4-$RUN_ID"
p6=$(create_paste "[$ip6]" "hello-ipv6-$RUN_ID")
expect_body "[$ip6]" "$p6" "hello-ipv6-$RUN_ID"
ok "paste create and retrieve over IPv4 and IPv6"

# Restart: same container, data kept, new process actually probed.
pid_before=$(docker inspect -f '{{.State.Pid}}' "$APP")
docker restart -t 15 "$APP" >/dev/null
[ "$(docker inspect -f '{{.State.Pid}}' "$APP")" != "$pid_before" ] || fail "restart did not start a new process"
wait_healthy
ip4=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").IPAddress}}" "$APP")
expect_body "$ip4" "$p4" "hello-ipv4-$RUN_ID"
ok "paste survives docker restart and restarted app serves it"

# Graceful shutdown: SIGTERM must exit 0 well inside Docker's grace period.
docker stop -t 15 "$APP" >/dev/null
[ "$(docker inspect -f '{{.State.ExitCode}}' "$APP")" = 0 ] || fail "app did not exit 0 on SIGTERM"
ok "SIGTERM shutdown exits 0"

# Recreate: new container, same volume.
docker rm "$APP" >/dev/null
start_app
wait_healthy
ip6=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").GlobalIPv6Address}}" "$APP")
expect_body "[$ip6]" "$p6" "hello-ipv6-$RUN_ID"
ok "paste survives container recreation (named volume)"

echo "All container runtime checks passed for $IMAGE"
