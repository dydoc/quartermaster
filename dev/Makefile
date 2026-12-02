# dev/Makefile — local development environment (k3d management cluster,
# Keycloak and Mailpit on Podman)
#
# Run from this directory:  make help
# Design: design/resource_portal_c4_container.adoc, "Local Development Environment".

SHELL := /bin/bash

# ─── Configuration ───────────────────────────────────────────────────────────
# The project uses Kubernetes 1.35. When bumping, use the newest patch of the minor.
# Tags use a dash (v1.35.10-k3s1), not GitHub's "+". List tags: https://hub.docker.com/r/rancher/k3s/tags
K3S_IMAGE   ?= rancher/k3s:v1.35.10-k3s1
NETWORK     ?= qm-dev
CLUSTER     := mgmt
KUBE_DIR    := .kube

# Supporting services: plain Podman containers on the same network as the cluster.
KEYCLOAK_IMAGE ?= quay.io/keycloak/keycloak:26.8.2
# 8180, because 8080 is used by the Structurizr docs server (design/)
KEYCLOAK_PORT  ?= 8180
KEYCLOAK_NAME  ?= qm-keycloak
MAILPIT_IMAGE  ?= docker.io/axllent/mailpit:v1.34.1
MAILPIT_UI_PORT   ?= 8025
MAILPIT_SMTP_PORT ?= 1025
MAILPIT_NAME   ?= qm-mailpit

# Podman machine (VM) dedicated to this project, so your default machine is left alone.
#   PODMAN_MACHINE=<name>  use another machine
#   PODMAN_MACHINE=none    native Podman (Linux), no VM
PODMAN_MACHINE ?= qm-dev
export PODMAN_MACHINE

# k3d talks to Podman through its Docker-compatible socket; podman itself is
# pointed at the same machine via its *root* connection (<machine>-root): the plain
# <machine> connection is the rootless one, even when the machine is rootful.
export DOCKER_HOST := $(shell ./scripts/podman-socket.sh)
ifneq ($(PODMAN_MACHINE),none)
export CONTAINER_CONNECTION := $(PODMAN_MACHINE)-root
endif

.PHONY: help preflight preflight-podman machine-status podman-machine network \
        dev-up dev-down dev-status dev-env \
        oidc-up oidc-down mailpit-up mailpit-down

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'

# ─── Podman machine ──────────────────────────────────────────────────────────

preflight: ## Check tools, Podman (rootful) and machine sizing; never changes the host
	@./scripts/preflight.sh

preflight-podman: ## Same checks, requiring only podman (used by oidc-/mailpit- targets)
	@./scripts/preflight.sh podman

machine-status: ## Show podman machines, which one is targeted/running, and how to change it
	@./scripts/machine-status.sh

podman-machine: ## Create the dedicated podman machine (rootful, 4 CPUs, 8 GiB) on request
	@./scripts/podman-machine.sh

network:
	@podman network exists $(NETWORK) || podman network create $(NETWORK) >/dev/null

# ─── Management cluster ──────────────────────────────────────────────────────

dev-up: preflight network ## Create the k3d management cluster
	@mkdir -p $(KUBE_DIR)
	@if k3d cluster list $(CLUSTER) >/dev/null 2>&1; then echo "cluster $(CLUSTER) already exists"; else \
	  k3d cluster create --config k3d/$(CLUSTER).yaml --image $(K3S_IMAGE) \
	    --kubeconfig-update-default=false --kubeconfig-switch-context=false || exit 1; fi
	@k3d kubeconfig get $(CLUSTER) > $(KUBE_DIR)/$(CLUSTER).yaml
	@echo; echo "Cluster ready. Use:  export KUBECONFIG=$$(pwd)/$(KUBE_DIR)/$(CLUSTER).yaml"

dev-down: ## Delete the management cluster (Keycloak/Mailpit and the network are left alone)
	@k3d cluster delete $(CLUSTER) 2>/dev/null || true
	@rm -rf $(KUBE_DIR)

dev-status: ## Show the cluster and the state of Keycloak and Mailpit
	@k3d cluster list
	@KUBECONFIG=$(KUBE_DIR)/$(CLUSTER).yaml kubectl get nodes 2>&1 || true
	@echo; podman ps -a --filter name='^($(KEYCLOAK_NAME)|$(MAILPIT_NAME))$$' \
	  --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'

dev-env: ## Print shell exports for the dev kubeconfig and Podman socket
	@echo "export PODMAN_MACHINE=$(PODMAN_MACHINE)"
	@echo "export DOCKER_HOST=$(DOCKER_HOST)"
	@echo "export KUBECONFIG=$$(pwd)/$(KUBE_DIR)/$(CLUSTER).yaml"

# ─── Keycloak (OIDC Identity Provider) ───────────────────────────────────────
# Realm: idp/realm.json, imported on first start. `oidc-down` removes the
# container, so every `oidc-up` starts from the committed realm (a clean reset).
# KC_HOSTNAME pins the issuer to the host URL browsers use; backchannel URLs stay
# dynamic so workloads in the cluster can reach Keycloak by container name.

oidc-up: preflight-podman network ## Start Keycloak with the "portal" realm (UI/issuer on localhost:8180)
	@if podman container exists $(KEYCLOAK_NAME); then \
	  podman start $(KEYCLOAK_NAME) >/dev/null; echo "$(KEYCLOAK_NAME) already exists; started"; else \
	  podman run -d --name $(KEYCLOAK_NAME) --network $(NETWORK) \
	    -p $(KEYCLOAK_PORT):8080 \
	    -e KC_BOOTSTRAP_ADMIN_USERNAME=admin -e KC_BOOTSTRAP_ADMIN_PASSWORD=admin \
	    -e KC_HOSTNAME=http://localhost:$(KEYCLOAK_PORT) \
	    -e KC_HOSTNAME_BACKCHANNEL_DYNAMIC=true \
	    -v "$$(pwd)/idp:/opt/keycloak/data/import:ro" \
	    $(KEYCLOAK_IMAGE) start-dev --import-realm >/dev/null; fi
	@printf 'Waiting for Keycloak'; \
	for i in $$(seq 1 60); do \
	  curl -fs http://localhost:$(KEYCLOAK_PORT)/realms/portal/.well-known/openid-configuration >/dev/null 2>&1 && { echo " ready"; break; }; \
	  printf '.'; sleep 2; \
	  [ $$i -eq 60 ] && echo " not ready yet; check: podman logs $(KEYCLOAK_NAME)"; \
	done
	@echo "  Issuer : http://localhost:$(KEYCLOAK_PORT)/realms/portal"
	@echo "  Admin  : http://localhost:$(KEYCLOAK_PORT)  (admin / admin)"
	@echo "  Users  : see dev/README.md (throwaway dev credentials)"

oidc-down: preflight-podman ## Remove the Keycloak container (state is reset on the next oidc-up)
	@podman rm -f $(KEYCLOAK_NAME) >/dev/null 2>&1 && echo "removed $(KEYCLOAK_NAME)" || echo "$(KEYCLOAK_NAME) not present"

# ─── Mailpit (SMTP sink) ─────────────────────────────────────────────────────

mailpit-up: preflight-podman network ## Start Mailpit (UI on localhost:8025, SMTP on localhost:1025)
	@if podman container exists $(MAILPIT_NAME); then \
	  podman start $(MAILPIT_NAME) >/dev/null; echo "$(MAILPIT_NAME) already exists; started"; else \
	  podman run -d --name $(MAILPIT_NAME) --network $(NETWORK) \
	    -p $(MAILPIT_UI_PORT):8025 -p $(MAILPIT_SMTP_PORT):1025 \
	    $(MAILPIT_IMAGE) >/dev/null; fi
	@echo "  UI   : http://localhost:$(MAILPIT_UI_PORT)"
	@echo "  SMTP : localhost:$(MAILPIT_SMTP_PORT) (from the cluster: $(MAILPIT_NAME):1025, no auth, no TLS)"

mailpit-down: preflight-podman ## Remove the Mailpit container (stored mails are discarded)
	@podman rm -f $(MAILPIT_NAME) >/dev/null 2>&1 && echo "removed $(MAILPIT_NAME)" || echo "$(MAILPIT_NAME) not present"
