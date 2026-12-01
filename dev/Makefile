# dev/Makefile — local development environment (k3d on Podman)
#
# Run from this directory:  make help
# Design: design/resource_portal_c4_container.adoc, "Local Development Environment".

SHELL := /bin/bash

# ─── Configuration ───────────────────────────────────────────────────────────
# Keep in sync with the production management cluster's Kubernetes minor version.
# PLACEHOLDER: v1.35 until the production minor is confirmed (then use the newest
# patch of that minor). Tags use a dash (v1.35.10-k3s1), not GitHub's "+".
# List tags: https://hub.docker.com/r/rancher/k3s/tags
K3S_IMAGE   ?= rancher/k3s:v1.35.10-k3s1
NETWORK     ?= qm-dev
CLUSTERS    := mgmt target
KUBE_DIR    := .kube

# Podman machine (VM) dedicated to this project, so your default machine is left alone.
#   PODMAN_MACHINE=<name>  use another machine
#   PODMAN_MACHINE=none    native Podman (Linux), no VM
PODMAN_MACHINE ?= qm-dev
export PODMAN_MACHINE

# k3d talks to Podman through its Docker-compatible socket; podman itself is
# pointed at the same machine via its connection of the same name.
export DOCKER_HOST := $(shell ./scripts/podman-socket.sh)
ifneq ($(PODMAN_MACHINE),none)
export CONTAINER_CONNECTION := $(PODMAN_MACHINE)
endif

.PHONY: help preflight machine-status podman-machine dev-up dev-down dev-status dev-env

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-14s %s\n", $$1, $$2}'

preflight: ## Check tools, Podman (rootful) and machine sizing; never changes the host
	@./scripts/preflight.sh

machine-status: ## Show podman machines, which one is targeted/running, and how to change it
	@./scripts/machine-status.sh

podman-machine: ## Create the dedicated podman machine (rootful, 4 CPUs, 8 GiB) on request
	@./scripts/podman-machine.sh

dev-up: preflight ## Create the shared network and the mgmt + target k3d clusters
	@podman network exists $(NETWORK) || podman network create $(NETWORK) >/dev/null
	@mkdir -p $(KUBE_DIR)
	@for c in $(CLUSTERS); do \
	  if k3d cluster list $$c >/dev/null 2>&1; then echo "cluster $$c already exists"; else \
	    k3d cluster create --config k3d/$$c.yaml --image $(K3S_IMAGE) \
	      --kubeconfig-update-default=false --kubeconfig-switch-context=false || exit 1; fi; \
	  k3d kubeconfig get $$c > $(KUBE_DIR)/$$c.yaml; \
	done
	@echo; echo "Clusters ready. Use:  export KUBECONFIG=$$(pwd)/$(KUBE_DIR)/mgmt.yaml"

dev-down: ## Delete both clusters and the shared network
	@for c in $(CLUSTERS); do k3d cluster delete $$c 2>/dev/null || true; done
	@podman network rm $(NETWORK) >/dev/null 2>&1 || true
	@rm -rf $(KUBE_DIR)

dev-status: ## Show clusters and node readiness
	@k3d cluster list
	@for c in $(CLUSTERS); do echo "--- $$c"; KUBECONFIG=$(KUBE_DIR)/$$c.yaml kubectl get nodes 2>&1 || true; done

dev-env: ## Print shell exports for the dev kubeconfigs and Podman socket
	@echo "export PODMAN_MACHINE=$(PODMAN_MACHINE)"
	@echo "export DOCKER_HOST=$(DOCKER_HOST)"
	@echo "export KUBECONFIG=$$(pwd)/$(KUBE_DIR)/mgmt.yaml"
