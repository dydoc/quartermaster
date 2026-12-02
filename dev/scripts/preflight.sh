#!/usr/bin/env bash
# Verify the host can run the local environment. Never modifies the host:
# on failure it explains the situation and prints the exact commands to fix it.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"

machine="${PODMAN_MACHINE:-qm-dev}"
MIN_CPUS="${MIN_CPUS:-4}"
MIN_MEM_MIB="${MIN_MEM_MIB:-7500}"   # "8 GiB" as reported by a VM is slightly under 8192

fail=0
err() { echo "  ✗ $*" >&2; fail=1; }
ok()  { echo "  ✓ $*"; }

echo "Preflight (podman target: ${machine}):"

# Tools to require; callers may pass a subset (e.g. `preflight.sh podman`).
TOOLS=("$@"); [[ ${#TOOLS[@]} -eq 0 ]] && TOOLS=(podman k3d kubectl)
for t in "${TOOLS[@]}"; do
  if command -v "$t" >/dev/null 2>&1; then ok "$t found"; else err "$t not found in PATH"; fi
done
if [[ $fail -ne 0 ]]; then
  echo "Install the missing tools (e.g. brew install k3d) and retry." >&2; exit 1
fi

if [[ "$machine" != "none" ]]; then
  if ! podman machine inspect "$machine" >/dev/null 2>&1; then
    err "podman machine '$machine' does not exist"
    echo >&2; "$here/machine-status.sh" >&2; exit 1
  fi
  state=$(podman machine inspect "$machine" --format '{{.State}}' 2>/dev/null)
  if [[ "$state" != "running" ]]; then
    err "podman machine '$machine' is $state"
    echo >&2; "$here/machine-status.sh" >&2; exit 1
  fi
  ok "podman machine '$machine' is running"
fi

if ! podman info >/dev/null 2>&1; then
  err "podman is not reachable (connection: ${CONTAINER_CONNECTION:-default})"; exit 1
fi
ok "podman reachable (socket: ${DOCKER_HOST:-native})"

rootless=$(podman info --format '{{.Host.Security.Rootless}}')
cpus=$(podman info --format '{{.Host.CPUs}}')
mem_mib=$(( $(podman info --format '{{.Host.MemTotal}}') / 1024 / 1024 ))

if [[ "$rootless" == "true" ]]; then
  err "podman is rootless; k3s needs privileged containers"
  if [[ "$machine" != "none" ]] && \
     [[ "$(podman machine inspect "$machine" --format '{{.Rootful}}' 2>/dev/null)" == "true" ]]; then
    echo "    note: machine '$machine' IS rootful, but podman is using connection '${CONTAINER_CONNECTION:-default}'," >&2
    echo "    which is rootless. Use '${machine}-root' (the Makefile sets it; for plain podman: --connection ${machine}-root)." >&2
    rootful_machine=1
  fi
else
  ok "podman is rootful"
fi
if (( cpus < MIN_CPUS )); then err "only $cpus CPUs available to containers (need >= $MIN_CPUS)"; else ok "$cpus CPUs"; fi
if (( mem_mib < MIN_MEM_MIB )); then err "only ${mem_mib} MiB RAM available to containers (need >= ${MIN_MEM_MIB})"; else ok "${mem_mib} MiB RAM"; fi

if [[ $fail -ne 0 ]]; then
  echo >&2; echo "How to fix:" >&2
  if [[ "${rootful_machine:-0}" == "1" && "$cpus" -ge "$MIN_CPUS" && "$mem_mib" -ge "$MIN_MEM_MIB" ]]; then
    echo "  (nothing to change on the machine; fix the connection as noted above)" >&2
  elif [[ "$machine" != "none" ]]; then
    cat >&2 <<FIX
  podman machine stop $machine
  podman machine set --rootful --cpus $MIN_CPUS --memory 8192 $machine
  podman machine start $machine
FIX
  else
    cat >&2 <<FIX
  sudo systemctl enable --now podman.socket
  export DOCKER_HOST=unix:///run/podman/podman.sock   # rootful system socket
  (and make sure the host has >= $MIN_CPUS CPUs and 8 GiB RAM free)
FIX
  fi
  exit 1
fi
echo "Preflight OK"
