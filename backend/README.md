# backend/

Go module shared by the gateway and the Approval Controller (ADR 0001).

- `api/v1`: portal CRD types (`portal.example.com/v1`): `ResourceCatalogue` (cluster-scoped), `ResourceRequest` and `ProvisionedResource` (namespaced, status subresource). Markers carry the CEL rules.
- `api/demo/v1`: stub `DemoResource` target CRD (`demo.portal.example.com/v1`).
- `cmd/{controller,gateway,demo-target}`: placeholders; later tickets fill them.
- `../dev/crds/`: generated CRD YAML. **Commit it** after any type change: `make crds`.
- `../dev/fixtures/`: demo catalogue entry, one `ResourceRequest` per phase, one `ProvisionedResource`. All live in namespace `portal`.

```sh
make crds       # regenerate DeepCopy + CRD YAML
make fixtures   # kubectl apply CRDs + fixtures to $KUBECONFIG (needs the dev/ cluster)
make test       # contract tests against a real kube-apiserver (envtest)
```

Contract tests need envtest assets (kube-apiserver, etcd); without `KUBEBUILDER_ASSETS` they skip.
`make fixtures` is not yet verified against the k3d cluster.

Immutable after create: every `ResourceRequest.spec` governance field (action, targetRef, resourceType, targetCluster, targetCRD, parameters, parameterSchema, approvalPolicy, approvalStages, requester). Not enforced by CEL (webhook/VAP, stretch): stage `dependsOn` ordering, requester/approver identity.
