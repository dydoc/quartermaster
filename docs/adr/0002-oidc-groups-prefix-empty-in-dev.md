# 0002. Dev k3s: empty OIDC groups prefix

Status: accepted for the local dev environment only (hackweek 2026)

## Context

The k3s API server in `dev/k3d/mgmt.yaml` validates Keycloak tokens. The design
matches approvers by plain IdP group names (`idpGroup`, `groupsClaim`), and the
Web App checks the same names. RBAC bindings for approvers (`dev/rbac/10-users.yaml`)
should use those names too.

## Decision

Set `--oidc-groups-prefix=` (empty) and `--oidc-username-prefix=-` (none). A Keycloak
group `approvers-a` is then the Kubernetes group `approvers-a`, one name everywhere.

## Consequences

- IdP groups share a namespace with Kubernetes built-in groups. A Keycloak group
  named `system:masters` would grant cluster-admin to its members.
- Accepted in dev: the realm (`dev/idp/realm.json`) is ours and holds only
  `approvers-a`, `approvers-b` and `platform-admins`.
- Not acceptable against a realm we do not control. There, set a prefix (e.g. `oidc:`)
  and bind RBAC to prefixed names, or reject reserved `system:` group names at the IdP.
- Requester create rights are bound to named users, not `system:authenticated`,
  which also contains every ServiceAccount.
