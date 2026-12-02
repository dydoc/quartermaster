#!/usr/bin/env bash
# Explain the Podman machine situation: which machines exist, which one this
# project targets ($PODMAN_MACHINE), which is running, and how to change it.
# Informational only; never modifies anything.
set -uo pipefail

target="${PODMAN_MACHINE:-qm-dev}"

if [[ "$target" == "none" ]]; then
  cat <<EOT
Podman mode : native (PODMAN_MACHINE=none) — no podman machine VM is used.
Socket      : ${DOCKER_HOST:-<resolved by scripts/podman-socket.sh>}
To use a VM instead: PODMAN_MACHINE=qm-dev make dev-up
EOT
  exit 0
fi

echo "Podman machines (project target: '$target'):"
printf '  %-3s %-24s %-8s %-5s %s\n' "" NAME STATE CPUS MEMORY
found=0; running_names=()
while IFS='|' read -r name default running cpus mem; do
  [[ -z "$name" ]] && continue
  name="${name%\*}"
  state=stopped; [[ "$running" == "true" ]] && { state=running; running_names+=("$name"); }
  mark=""; [[ "$name" == "$target" ]] && { mark="→"; found=1; }
  printf '  %-3s %-24s %-8s %-5s %s%s\n' "$mark" "$name" "$state" "$cpus" "$mem" \
    "$([[ "$default" == "true" ]] && echo '  (podman default)')"
done < <(podman machine list --format '{{.Name}}|{{.Default}}|{{.Running}}|{{.CPUs}}|{{.Memory}}' 2>/dev/null)
echo

if [[ $found -eq 0 ]]; then
  cat <<EOT
Target machine '$target' does not exist. Create it (rootful, sized for the k3s cluster, Keycloak and Mailpit):
  make podman-machine            # or: podman machine init $target --rootful --cpus 4 --memory 8192 --now
EOT
  exit 0
fi

is_running=0
for n in "${running_names[@]:-}"; do [[ "$n" == "$target" ]] && is_running=1; done

if [[ $is_running -eq 0 ]]; then
  others=""
  for n in "${running_names[@]:-}"; do [[ -n "$n" ]] && others+="$n "; done
  if [[ -n "$others" ]]; then
    echo "'$target' is stopped, but ${others% } is running. Podman usually runs one machine at a time, so:"
    for n in $others; do echo "  podman machine stop $n"; done
  else
    echo "'$target' is stopped. Start it with:"
  fi
  echo "  podman machine start $target"
else
  echo "'$target' is running."
fi

cat <<EOT

To use a different machine:   PODMAN_MACHINE=<name> make dev-up
To use native Podman (Linux): PODMAN_MACHINE=none make dev-up
EOT
