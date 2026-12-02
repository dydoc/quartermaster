#!/usr/bin/env bash
# Create the dedicated Podman machine for this project. Only runs on request
# (`make podman-machine`); dev-up never creates VMs implicitly.
set -euo pipefail

name="${PODMAN_MACHINE:-qm-dev}"
cpus="${MACHINE_CPUS:-4}"
mem="${MACHINE_MEMORY_MIB:-8192}"

if [[ "$name" == "none" ]]; then
  echo "PODMAN_MACHINE=none: native Podman is used, nothing to create." >&2; exit 1
fi

if podman machine inspect "$name" >/dev/null 2>&1; then
  echo "Machine '$name' already exists. Adjust it with:" >&2
  echo "  podman machine stop $name" >&2
  echo "  podman machine set --rootful --cpus $cpus --memory $mem $name" >&2
  echo "  podman machine start $name" >&2
  exit 0
fi

echo "Creating machine '$name' (rootful, $cpus CPUs, $mem MiB)…"
echo "Note: if another machine is running, stop it first (podman machine stop <name>)."
podman machine init "$name" --rootful --cpus "$cpus" --memory "$mem" --now
