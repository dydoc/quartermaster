# Local development environment

What you get: a k3d **management cluster**, plus **Keycloak** (OIDC) and **Mailpit** (SMTP sink) as plain Podman containers. Design: `design/resource_portal_c4_container.adoc`, section "Local Development Environment".

All commands are run from this directory (`dev/`). `make help` lists every target.

## Quick start

### 1. Install the tools (once)

`podman`, `k3d` and `kubectl`. On macOS: `brew install podman k3d kubectl`. On Linux, use your distro's packages.

### 2. Create the Podman machine (once, macOS and other VM-based hosts)

The project uses its own rootful Podman machine, `qm-dev`, so your existing machine is not touched.

```sh
make machine-status     # shows which machines exist and which one is targeted
make podman-machine     # creates qm-dev: rootful, 4 CPUs, 8 GiB RAM, and starts it
```

Podman usually runs one machine at a time: if another machine is running, `machine-status` tells you to stop it first (`podman machine stop <name>`).

On a Linux host with native Podman, skip this step and prefix every `make` command with `PODMAN_MACHINE=none` (or export it once). The host must be able to run privileged containers (rootful Podman).

### 3. Start the environment

```sh
make dev-up        # management cluster (k3d-mgmt)
make oidc-up       # Keycloak
make mailpit-up    # Mailpit
```

Each target runs a preflight check first. If something is wrong (missing tool, machine stopped or too small, rootless Podman), it says what and prints the exact commands to fix it. It never changes your machine by itself.

Check everything:

```sh
make dev-status
```

### 4. Point your tools at it

```sh
eval "$(make -s dev-env)"      # sets DOCKER_HOST, PODMAN_MACHINE and KUBECONFIG for this shell
kubectl get nodes
```

The cluster kubeconfig is written to `dev/.kube/mgmt.yaml` (git-ignored). Your `~/.kube/config` is never modified.

| Service      | URL / address                                              | Credentials                  |
|--------------|------------------------------------------------------------|------------------------------|
| Keycloak     | http://localhost:8180 (issuer: `/realms/portal`)           | admin console: `admin` / `admin` |
| Mailpit UI   | http://localhost:8025                                      | none                         |
| Mailpit SMTP | `localhost:1025` (from the cluster: `qm-mailpit:1025`)     | none, no TLS                 |
| Cluster API  | see `KUBECONFIG` above                                     | kubeconfig                   |

### 5. Stop

```sh
make mailpit-down
make oidc-down      # also discards Keycloak state; the next oidc-up re-imports the committed realm
make dev-down       # deletes the cluster; leaves the Podman machine and network
```

To free the VM's memory when you are done for the day: `podman machine stop qm-dev`.

## Verify that it works

Run these from `dev/` after `make dev-up oidc-up mailpit-up`. Each step says what you should see.

### 0. Environment

```sh
make dev-status                  # cluster listed, node Ready; qm-keycloak and qm-mailpit "Up"
eval "$(make -s dev-env)"        # KUBECONFIG, DOCKER_HOST and PODMAN_MACHINE for this shell
```

### 1. Kubernetes (k3s)

```sh
kubectl config current-context   # k3d-mgmt  (if not, you are talking to the wrong cluster: stop)
echo "$KUBECONFIG"               # ends in dev/.kube/mgmt.yaml
kubectl get nodes                # one node, Ready
kubectl get --raw /readyz        # ok
kubectl get pods -A              # coredns, local-path-provisioner, metrics-server Running
```

### 2. Keycloak

```sh
curl -s http://localhost:8180/realms/portal/.well-known/openid-configuration | python3 -m json.tool | grep -E '"(issuer|token_endpoint|jwks_uri)"'
```

Expect `issuer` on `http://localhost:8180/realms/portal`. Then open <http://localhost:8180>, log in as `admin` / `admin`, switch to realm `portal` and check the users (alice, bob, carol, dana) and groups (`approvers-a`, `approvers-b`, `platform-admins`). If it is not ready: `podman logs qm-keycloak`.

### 3. Mailpit

```sh
printf 'From: alice@example.test\nTo: bob@example.test\nSubject: smoke test\n\nhello\n' | \
  curl -s --url smtp://localhost:1025 --mail-from alice@example.test --mail-rcpt bob@example.test -T -
```

The message appears at <http://localhost:8025> with From and To filled in. (`--mail-from`/`--mail-rcpt` only set the SMTP envelope. Without `From:`/`To:` headers in the message, Mailpit shows an empty From and `[Undisclosed recipients]`.)

### 4. From inside the cluster

The portal's components will run in the cluster, so check that they can reach both services by container name:

```sh
kubectl run net-check --rm -it --restart=Never --image=curlimages/curl --command -- sh -c '
  curl -s http://qm-keycloak:8080/realms/portal/.well-known/openid-configuration | grep -o "\"jwks_uri\":\"[^\"]*\"";
  printf "From: a@example.test\nTo: b@example.test\nSubject: from cluster\n\nhi\n" | \
    curl -s --url smtp://qm-mailpit:1025 --mail-from a@example.test --mail-rcpt b@example.test -T - && echo mail sent'
```

Expect `"jwks_uri":"http://qm-keycloak:8080/realms/portal/protocol/openid-connect/certs"` and `mail sent`; the mail then shows up in Mailpit.

The discovery document deliberately mixes hosts: `issuer` and `authorization_endpoint` use `localhost:8180` (for browsers and token `iss` checks), while `token_endpoint`, `introspection_endpoint` and `jwks_uri` use `qm-keycloak:8080` (for pods). A portal OIDC client therefore needs the issuer set to `http://localhost:8180/realms/portal` and must be able to fetch discovery and keys from `qm-keycloak:8080`; many libraries reject an issuer that differs from the discovery URL unless overridden.

If a step fails, see Troubleshooting.

## Configuration

Override on the command line or in the environment, e.g. `make oidc-up KEYCLOAK_PORT=8181`.

| Variable                          | Default                        | Meaning |
|-----------------------------------|--------------------------------|---------|
| `PODMAN_MACHINE`                  | `qm-dev`                       | Podman machine to use; `none` = native Podman (no VM) |
| `K3S_IMAGE`                       | `rancher/k3s:v1.35.10-k3s1`    | k3s image; the project uses Kubernetes 1.35 |
| `KEYCLOAK_PORT`                   | `8180`                         | Host port (8080 is used by the Structurizr docs server) |
| `MAILPIT_UI_PORT`, `MAILPIT_SMTP_PORT` | `8025`, `1025`            | Host ports |
| `KEYCLOAK_IMAGE`, `MAILPIT_IMAGE` | pinned in the Makefile         | Container images |
| `MACHINE_CPUS`, `MACHINE_MEMORY_MIB` | `4`, `8192`                 | Sizing used by `make podman-machine` |

## Troubleshooting

- **`podman machine 'qm-dev' does not exist` / `is stopped`**: run `make machine-status`; it prints the exact command.
- **Podman is rootless**: k3s needs privileged containers. Fix the machine with `podman machine set --rootful <name>` (stop it first), or use a rootful native socket on Linux.
- **Port already in use**: change the port, e.g. `make oidc-up KEYCLOAK_PORT=8181`.
- **Keycloak not ready**: `podman logs qm-keycloak`.
- **Start over**: `make mailpit-down oidc-down dev-down`, then bring everything up again.


## Local Keycloak realm (`idp/realm.json`)

Realm `portal`, client `claimant` (public, PKCE, redirect `http://localhost:8000/*`,
post-logout redirect `http://localhost:8000/`).

- Tokens carry `preferred_username`, `given_name`, `family_name`, `name`, `email`
  and `email_verified` (the `profile` and `email` scopes) and `groups`, without
  the leading `/`.
- Access tokens last 30 minutes.
- Keycloak imports the realm only into an empty database. After changing
  `idp/realm.json`, run `make oidc-down oidc-up` to apply it.

**Throwaway credentials, for local development only. Never reuse them anywhere else.**

| User  | Password       | Groups            | Role in the portal |
|-------|----------------|-------------------|--------------------|
| alice | `dev-password` | –                 | requester          |
| bob   | `dev-password` | `approvers-a`     | approver           |
| carol | `dev-password` | `approvers-b`     | approver           |
| dana  | `dev-password` | `platform-admins` | Platform Admin     |

Keycloak admin console: `admin` / `admin`.
