# app/backend/Makefile: Go module shared by the gateway and the Approval Controller.
CONTROLLER_GEN ?= go run sigs.k8s.io/controller-tools/cmd/controller-gen@v0.20.1
CRD_DIR        := ../../dev/crds
KUBECTL_BIN    ?= kubectl
# fixtures only ever talk to this context (k3d-mgmt per dev/README.md); override per developer
EXPECTED_CONTEXT ?= k3d-mgmt
# dev cluster kubeconfig written by `make -C ../../dev dev-up`; fixtures never uses your default ~/.kube/config
DEV_DIR        := ../../dev
KUBECONFIG_FILE ?= $(abspath $(DEV_DIR)/.kube/mgmt.yaml)
KUBECTL        ?= $(KUBECTL_BIN) --kubeconfig $(KUBECONFIG_FILE) --context $(EXPECTED_CONTEXT)
# envtest assets (kube-apiserver + etcd); install with: go run sigs.k8s.io/controller-runtime/tools/setup-envtest@latest use -p path
ENVTEST_ASSETS ?= $(shell ls -d "$$HOME"/Library/Application\ Support/io.kubebuilder.envtest/k8s/* "$$HOME"/.local/share/kubebuilder-envtest/k8s/* 2>/dev/null | head -1)

.PHONY: help generate crds check-context fixtures test

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-12s %s\n", $$1, $$2}'

generate: ## Regenerate DeepCopy methods
	$(CONTROLLER_GEN) object paths=./api/...

crds: generate ## Regenerate CRD YAML into dev/crds/ (commit the result)
	$(CONTROLLER_GEN) crd paths=./api/... output:crd:artifacts:config=$(CRD_DIR)

check-context: # make sure the dev kubeconfig exists and points at the expected, reachable cluster
	@ctx=$$($(KUBECTL_BIN) --kubeconfig $(KUBECONFIG_FILE) config current-context 2>/dev/null); \
	if [ -n "$$ctx" ] && [ "$$ctx" != "$(EXPECTED_CONTEXT)" ]; then \
	  echo "current context '$$ctx' in $(KUBECONFIG_FILE) != '$(EXPECTED_CONTEXT)': refusing (override with EXPECTED_CONTEXT=...)"; exit 1; fi; \
	if [ -z "$$ctx" ] || ! $(KUBECTL) cluster-info >/dev/null 2>&1; then \
	  echo "'$(EXPECTED_CONTEXT)' missing or unreachable via $(KUBECONFIG_FILE): running 'make -C $(DEV_DIR) dev-up' (idempotent)"; \
	  $(MAKE) -C $(DEV_DIR) dev-up || exit 1; \
	  $(KUBECTL) cluster-info >/dev/null 2>&1 || { echo "cluster '$(EXPECTED_CONTEXT)' still unreachable after dev-up; see $(DEV_DIR)/README.md"; exit 1; }; \
	fi

fixtures: check-context ## Apply CRDs + fixtures to the dev cluster (runs dev-up if kubeconfig missing/unreachable)
	$(KUBECTL) apply -f $(CRD_DIR)
	$(KUBECTL) wait --for=condition=Established crd --all --timeout=30s
	$(KUBECTL) apply -f ../../dev/fixtures/ -R
	@# status is a subresource, so a plain apply drops it: write it separately
	@for f in ../../dev/fixtures/requests/*.yaml ../../dev/fixtures/20-provisioned.yaml; do \
	  $(KUBECTL) apply --server-side --force-conflicts --subresource=status -f $$f || exit 1; done

test: ## Run tests (contract tests need envtest assets, else they skip)
	KUBEBUILDER_ASSETS='$(ENVTEST_ASSETS)' go test --count=1 ./...
