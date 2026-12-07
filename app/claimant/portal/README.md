# Claimant portal

The Claimant web UI. It handles OIDC login and the user session, and talks to
the K8s gateway over HTTP/JSON plus SSE. It has no Kubernetes client of its own.

For how it works, read [ARCHITECTURE.md](ARCHITECTURE.md). For a guided tour of the
code, aimed at readers new to Elixir, see [WALKTHROUGH.md](WALKTHROUGH.md).

## Run it locally

```sh
# 1. Keycloak with the "portal" realm (from the repo's dev/ directory)
cd dev && make oidc-up

# 2. The app
cd app/claimant/portal
mix setup
mix phx.server          # http://localhost:8000
```

Use port **8000**: it is the only redirect URI registered for the Keycloak
client `claimant` (`dev/idp/realm.json`). Sign in as `alice`, `bob` or `carol`
(passwords in `dev/README.md`).

If you change `dev/idp/realm.json`, Keycloak does not re-import over an
existing realm: run `make oidc-down oidc-up` in `dev/`.

Without a gateway running you will see `gateway SSE ended` and
`gateway poll failed` warnings every couple of seconds. That is expected: the
SSE consumer falls back to polling, and keeps retrying.

## Configuration

Read in `config/runtime.exs`. Outside the dev and test environments (`prod`)
every variable marked *required* must be set: the app refuses to boot rather
than use a localhost default.

| Variable | Dev default | Purpose |
|---|---|---|
| `PORT` | `8000` | HTTP port |
| `PHX_HOST` | – | Public hostname (*required* in prod; used for URLs and the WebSocket origin check) |
| `OIDC_ISSUER` | `https://qm-keycloak:8443/realms/portal` | Keycloak realm URL (*required* in prod, must be https). `qm-keycloak` must resolve to 127.0.0.1 (`dev/README.md`) |
| `OIDC_CA_FILE` | `../../dev/.pki/ca.crt` if it exists (dev only) | PEM of the CA that signed Keycloak's certificate; unset uses the system trust store. A set but missing file stops the app at boot |
| `OIDC_CLIENT_ID` | `claimant` | Public client with PKCE (*required* in prod) |
| `OIDC_REDIRECT_URI` | `http://localhost:8000/auth/callback` | Must be registered on the client (*required* in prod) |
| `OIDC_POST_LOGOUT_REDIRECT_URI` | `http://localhost:8000/` (dev only) | Where Keycloak returns after logout; must be registered on the client |
| `OIDC_GROUPS_CLAIM` | `groups` | Token claim holding the user's groups |
| `GATEWAY_URL` | `http://localhost:8090` | K8s gateway base URL (*required* in prod) |
| `GATEWAY_TOKEN` | `dev-gateway-token` | Shared bearer token for the gateway (*required* in prod, never log it) |
| `GATEWAY_POLL_MS` | `2000` | Polling interval when SSE is unavailable |

## How the pieces fit

- **Login:** authorization-code flow with PKCE, `state` and `nonce` (`oidcc`).
  `Portal.Auth` is the entry point; `PortalWeb.AuthController` the routes.
- **Session:** the browser cookie holds only an opaque session id. The user's
  OIDC token and claims live server-side in `Portal.SessionStore` (ETS), so a
  restart means signing in again. Sessions last as long as the access token;
  there is no refresh logic. When the gateway answers 401, call
  `PortalWeb.Plugs.RequireUser.session_expired/1`.
- **Logout:** ends the portal session and the Keycloak session
  (RP-initiated logout), so the next sign-in asks for credentials.
- **Gateway:** `Portal.Gateway` is the HTTP client. Reads use the shared bearer
  token; writes also forward the user's token in `X-User-Token`.
  `Portal.Gateway.EventStream` consumes `GET /events` and rebroadcasts on
  `Portal.PubSub` (topic `gateway:events`). The gateway streams every object, so
  subscribers **must** filter per user before showing anything.

## Tests

```sh
mix test
mix precommit    # compile with warnings as errors, format, test
```

The login callback's success path is only verified by hand against Keycloak.
