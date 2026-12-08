# 0001. Hackweek ADR: Web App = Phoenix + thin Go k8s gateway

Status: proposed (hackweek 2026, pending internal discussion)

## Context

The design (`design/resource_portal_c4_container.adoc`) treats the Web App as one
deployable that runs a Kubernetes SharedInformer, writes as the logged-in user,
and serves the UI. For the 2-day demo the UI is Elixir/Phoenix. Research
(branches `research/elixir-phoenix-k8s-feasibility`, `research/web-app-stack-options`)
found the informer (list+watch, relist on 410, store, stall detection) is the
largest Elixir gap, about 6-9h including tests.

## Components

Three components, named after the design vocabulary (the first two together
are the design's "Web App" container):

| Name | What it is | Tech | Owner |
|---|---|---|---|
| **Portal UI** | The Phoenix app. Login, catalogue, request form, approver decisions, status pages. Holds the user-facing business rules: validation and the Approver Resolver. | Elixir/Phoenix | FE |
| **K8s Gateway** | Thin Go service, the Portal UI's only door to Kubernetes. Keeps a live cache of the portal objects, serves reads and change events, performs writes on behalf of the logged-in user. No business rules. | Go | BE |
| **Approval Controller** | The operator that drives a request's lifecycle: watches `ResourceRequest`, tracks approval stages, provisions the target resource, records `ProvisionedResource`, sends notifications. | Go, controller-runtime | BE |

```
User -OIDC-> Portal UI --HTTP/JSON + SSE--> K8s Gateway --> Kubernetes API <-- Approval Controller
             (Phoenix)                       (Go)           (CRDs = the contract)   (Go) -> Mailpit
                                                                                          -> target resource
```

- The Portal UI and the Approval Controller never talk directly; they
  communicate only through the three CRDs (`ResourceCatalogue`,
  `ResourceRequest`, `ProvisionedResource`).
- Gateway and controller share one Go module (`app/backend/`) and the CRD types
  but are separate binaries. Only the gateway handles user tokens; only the
  controller provisions resources.
- In discussion, say "gateway" or "controller" rather than "the backend".

## Decision

The Web App is two processes:

- **Phoenix** owns OIDC login/session, the Approver Resolver (`idpGroup`,
  `explicitUsers`), `parameterSchema` validation, handlers and all UI.
- **Go k8s gateway** (`app/backend/cmd/gateway`) owns the informer for
  `ResourceRequest`, `ProvisionedResource` and `ResourceCatalogue`, serves
  reads from cache, streams changes over SSE, and performs writes with the
  user's forwarded OIDC token. It contains no business logic.

Link: plain HTTP/JSON returning raw k8s object JSON; SSE `GET /events` for
changes; `POST /requests`, `POST /requests/:name/decisions` for writes
(user token in `X-User-Token`). FE and BE agree on shapes via the CRD types,
not a second API schema. Phoenix falls back to polling list endpoints if SSE
misbehaves.

`POST /requests/:name/decisions` is forward-only: the Portal UI sends
`{namespace, resourceVersion, stageIndex, stage, decisions}` (the stage's full
new decisions list) and the gateway turns it into a JSON patch on
`status` (test `resourceVersion`, test the stage name, set `decisions`) with the
user's token. It does not read its cache, stamp the approver or timestamp, decode
the token or retry; a stale `resourceVersion` fails the patch (409/422 from
Kubernetes, passed through) and the portal re-reads. Append-only, approver identity
and eligibility are enforced by the Status Policy (ValidatingAdmissionPolicy).

Gateway lives in the same Go module as the Approval Controller (`app/backend/`) so
it shares CRD types.

## Consequences

- Departs from "Web App is one monolith"; the gateway is an implementation
  detail of the Web App's k8s access.
- Per-user visibility filtering stays in Phoenix (gateway reads via its own
  service account, as the design's informer already does).
- Phoenix to gateway auth is a shared static bearer token. Production would
  need mTLS and per-user read enforcement; out of scope for the demo.
- The stretch `teamLabel` resolver placement (Elixir vs Go endpoint) is
  deliberately undecided.

## Demo security posture

Enforced in the demo:
- Writes to Kubernetes use the logged-in user's OIDC token only; the gateway
  never writes with its own service account.
- CRD CEL: all `ResourceRequest.spec` governance fields immutable
  (`action`, `targetRef`, `resourceType`, `targetCluster`, `targetCRD`,
  `parameters`, `parameterSchema`, `approvalPolicy`, `approvalStages`,
  `requester`), so approvers always see the final parameters; changing a
  request means a new request. `phase` enum validated.
- The controller derives `phase` itself, re-validates parameters against the
  current catalogue entry, and counts unique approver identities.
- Phoenix filters reads per user (requester, or eligible approver); the
  gateway is reachable only from Phoenix over a shared static token.

Not enforced unless the minimal VAP ticket is pulled into scope (or the
stretch Status Policy and Admission Webhook are built):
- `spec.requester` and `decision.approver` are client-supplied; the API server
  does not check them against the caller.
- Approvers hold `patch` on `resourcerequests/status`, so they can write any
  status field directly via the API.
- A user can create a `ResourceRequest` with a forged `spec.approvalStages`.

- A bad catalogue entry is possible: stage `dependsOn` order and
  `requiredApprovals` <= approver pool size are not checked (catalogue
  webhook, stretch). The demo catalogue is one hand-written entry.

Known gaps (out of scope for the demo): static shared token instead of mTLS
between Phoenix and the gateway; no per-user read enforcement in the gateway;
empty `oidc-groups-prefix` means an IdP group named `system:masters` would
grant cluster admin (dev realm is ours); dev credentials in `dev/idp/realm.json`.

## Demo operating decisions

- One https hostname for Keycloak, shared by browser, Phoenix and the
  apiserver (apiserver requires an https OIDC issuer); self-signed CA mounted
  into k3s; timeboxed to about 1h.
- Phoenix keeps the user's OIDC token server-side (ETS/GenServer store) behind
  an opaque encrypted session-id cookie; a Phoenix restart means re-login.
- Keycloak access tokens last at least 30 minutes; no refresh handling, expiry
  redirects to login.
- Day-1 integration gate is a checkpoint: on failure the FE continues on
  canned gateway responses and day 2 starts with the integration fix.
- C4 docs and the Structurizr workspace are updated after the demo, and only
  if this ADR is accepted.
