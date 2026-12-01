#!/usr/bin/env bash
# Print the DOCKER_HOST value k3d should use to talk to Podman.
# Resolution order:
#   1. $DOCKER_HOST, if already set
#   2. the socket of the project's podman machine ($PODMAN_MACHINE, default qm-dev)
#   3. the native Podman socket, when PODMAN_MACHINE=none
set -euo pipefail

machine="${PODMAN_MACHINE:-qm-dev}"

if [[ -n "${DOCKER_HOST:-}" ]]; then
  echo "$DOCKER_HOST"; exit 0
fi

if [[ "$machine" != "none" ]]; then
  # A missing machine yields an empty value; preflight reports it with guidance.
  sock=$(podman machine inspect "$machine" --format '{{.ConnectionInfo.PodmanSocket.Path}}' 2>/dev/null || true)
  [[ -n "$sock" ]] && echo "unix://$sock"
  exit 0
fi

sock=$(podman info --format '{{.Host.RemoteSocket.Path}}' 2>/dev/null || true)
if [[ -n "$sock" ]]; then echo "$sock"; exit 0; fi
echo "podman-socket.sh: cannot determine the native Podman socket; set DOCKER_HOST" >&2
exit 1
