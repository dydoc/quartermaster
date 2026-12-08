# app/backend/

Go module shared by the gateway and the Approval Controller (ADR 0001).

- `api/v1`: portal CRD types (`portal.example.com/v1`): `ResourceCatalogue` (cluster-scoped), `ResourceRequest` and `ProvisionedResource` (namespaced, status subresource). Markers carry the CEL rules.
- `api/demo/v1`: stub `DemoResource` target CRD (`demo.portal.example.com/v1`).
- `cmd/gateway`: HTTP/JSON + SSE front for the portal (ADR 0001). Informer on its own ServiceAccount, writes with the forwarded user token only. Env: `GATEWAY_TOKEN` (required), `GATEWAY_ADDR`, `GATEWAY_K8S_API` + `GATEWAY_K8S_TOKEN` [+ `GATEWAY_K8S_CA_FILE`] (else in-cluster; never kubeconfig), `GATEWAY_CANNED=true` + `FIXTURES_DIR` (fixtures, no cluster, writes 501).
  - `POST /requests/{name}/decisions` is forward-only. Body: `{namespace, resourceVersion, stageIndex, stage, decisions}`, `decisions` = that stage's full new list. The gateway sends one JSON patch as the user (test `/metadata/resourceVersion`, test `/status/approvalStages/N/name`, add `/status/approvalStages/N/decisions`). No cache read, stamping, JWT decode or retry. A stale `resourceVersion` comes back from Kubernetes as 409 or 422 (a failed patch `test` is 422): re-read and resend. Policy denials are 403 `forbidden` (the policy sets `reason: Forbidden`), so 422 means stale or malformed, never a policy denial. A k8s 401 becomes `{"error":"user_token"}`. Safe only with the Status Policy (`dev/policy/`), which enforces append-only, approver == caller and eligibility.
- `cmd/{controller,demo-target}`: placeholders; later tickets fill them.
- `../../dev/crds/`: generated CRD YAML. **Commit it** after any type change: `make crds`.
- `../../dev/fixtures/`: demo catalogue entry, one `ResourceRequest` per phase, one `ProvisionedResource`. All live in namespace `portal`.

```sh
make crds       # regenerate DeepCopy + CRD YAML
make fixtures   # kubectl apply CRDs + fixtures to $KUBECONFIG (needs the dev/ cluster)
make test       # contract + gateway integration tests against a real kube-apiserver (envtest)
```

Contract tests need envtest assets (kube-apiserver, etcd); without `KUBEBUILDER_ASSETS` they skip.
`make fixtures` is verified on the k3d dev cluster (k3s v1.35) and on envtest: CRDs, fixtures and status all land.

Immutable after create: every `ResourceRequest.spec` governance field (action, targetRef, resourceType, targetCluster, targetCRD, parameters, parameterSchema, approvalPolicy, approvalStages, requester). Not enforced by CEL (webhook/VAP, stretch): stage `dependsOn` ordering, requester/approver identity.

Gotcha: gofmt rewrites `''` inside Go comments into a curly quote, which breaks CEL markers. Write `size(x) > 0` instead of `x != ''`. The contract tests fail loudly if this happens.
Also unchecked until the catalogue webhook exists: `dependsOn` pointing only to earlier stages, `requiredApprovals` <= pool size.
