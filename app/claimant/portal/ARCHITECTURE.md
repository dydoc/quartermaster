# How the Portal works

For running it and its settings, see [README.md](README.md). For why the Portal
talks to a separate Go gateway, see
`docs/adr/0001-hackweek-web-app-phoenix-plus-go-k8s-gateway.md`.

The Portal is the Claimant web UI. It signs users in through Keycloak and
talks to Kubernetes only through the K8s Gateway, which passes raw Kubernetes
object JSON through. It never talks to the Approval Controller; the two meet
only in the CRDs. New to Elixir? See the [code walkthrough](WALKTHROUGH.md).

## Modules

All under `lib/`.

| Module | Responsibility |
|---|---|
| `Portal.Auth` | OIDC flow: login URL, finishing a login, logout URL (wraps `oidcc`). |
| `Portal.SessionStore` | Server-side sessions (ETS). Holds each user's tokens and claims. |
| `Portal.Gateway` | HTTP client for the gateway. |
| `Portal.Gateway.EventStream` | Reads the gateway's SSE stream, rebroadcasts on PubSub, polls if SSE is down. |
| `Portal.Gateway.SSE` | SSE parser (no I/O). |
| `PortalWeb.AuthController` | `/auth/login`, `/auth/callback`, `/auth/logout`. |
| `PortalWeb.Plugs.FetchUser` | Assigns `current_user` from the session. |
| `PortalWeb.Plugs.RequireUser` | Redirects anonymous users to login; `session_expired/1` for gateway 401s. |
| `PortalWeb.Plugs.StashSessionId` | Keeps the session id available to logout after a CSRF failure clears the cookie. |

## Sessions

The browser cookie (signed and encrypted) holds only an opaque session id. The
user's access token, ID token, name and groups stay in `Portal.SessionStore`,
so the token never reaches the browser.

A session lasts as long as the access token (30 minutes, set in
`dev/idp/realm.json`). There is no refresh: when it expires the user signs in
again. A restart empties the store, which also means signing in again.

## Sign-in and sign-out

```mermaid
sequenceDiagram
    participant B as Browser
    participant P as Portal
    participant K as Keycloak

    B->>P: GET /auth/login
    P->>P: make state, nonce, PKCE verifier (kept in the cookie session)
    P->>K: push the authorization request
    K-->>P: request_uri
    P-->>B: 302 to Keycloak
    B->>K: user logs in
    K-->>B: 302 to /auth/callback?code&state
    B->>P: GET /auth/callback
    P->>P: check state
    P->>K: exchange the code (PKCE verifier, nonce)
    K-->>P: ID token and access token
    P->>P: validate the tokens, store the user, renew the cookie session
    P-->>B: 302 to /
```

- Public client with PKCE; there is no client secret.
- `oidcc` pushes the authorization request because Keycloak advertises that
  endpoint, so the login redirect carries a `request_uri`.
- `Portal.Auth` declares `none` as a token auth method (Keycloak does not list
  it for public clients). Plain-http providers are accepted only in the dev
  environment.
- The Portal requests `openid groups`; `profile` and `email` are default
  scopes of the Keycloak client.

**Sign-out** deletes the server-side session, then redirects to Keycloak's
end-session URL with the stored ID token as a hint, so the next sign-in asks for
credentials. If no logout URL can be built, it falls back to a local logout.

Logout has its own router pipeline (`:browser_logout`) where a stale CSRF token
clears the session instead of answering 403, so a repeated or stale logout
still ends up signed out. Every other route keeps normal CSRF protection.

## Gateway

`Portal.Gateway` is a `Req` client. Reads send the shared bearer token. Writes
(`create_request/2`, `append_decision/3`) also send the user's token in
`X-User-Token`, and the gateway uses only that token against Kubernetes.

| Error | Meaning | Handle with |
|---|---|---|
| `:unauthorized` | The user's token expired or was rejected (401 with `{"error": "user_token"}`). | `RequireUser.session_expired/1` |
| `:gateway_unauthorized` | Any other 401: the shared `GATEWAY_TOKEN` was refused. | Treat as a configuration problem, not a login problem. |
| `{:forbidden, body}`, `:not_found`, `{:http, status, body}`, `{:transport, reason}` | As named. | |

`EventStream` connects to `GET /events` and broadcasts on `Portal.PubSub`,
topic `"gateway:events"`:

- `{:gateway_event, %{event: type, data: json}}` from the stream.
- `{:gateway_snapshot, %{requests: [...], provisioned: [...]}}` when polling.

If SSE is unavailable it polls every 2 seconds (one poll at a time) and retries
SSE every 30 seconds, logging a warning each time something fails.

**Subscribers must filter per user.** The gateway reads with its own service
account, so the stream carries every user's objects. Never show or forward
these messages unfiltered.

## Adding a page

1. Add the route to the `:browser` scope in `router.ex`.
2. For signed-in pages, `plug PortalWeb.Plugs.RequireUser`. `@current_user` is
   then always a map.
3. Fetch data with `Portal.Gateway`; on `{:error, :unauthorized}` call
   `RequireUser.session_expired/1`.
4. Pass `current_user={@current_user}` to `<Layouts.app>`.

## Good to know

- **Nothing subscribes to `"gateway:events"` yet.** The only page is the home
  page, so the stream is broadcast but not consumed.
- **The gateway contract is only exercised by tests.** The endpoints and the
  401 body (`{"error": "user_token"}`) are checked against stubs and a local
  streaming server, not a running gateway.
- **`Portal.Gateway` writes need a user token.** `create_request/2` and
  `append_decision/3` only accept a binary token; passing `nil` raises a
  `FunctionClauseError` instead of returning an error. Call them behind
  `RequireUser`.
- **The SSE reader and the poll are tasks linked to `EventStream`.** If one
  crashes, `EventStream` crashes too and its supervisor restarts it. `poll/0`
  rescues errors so a failed poll only logs a warning; the SSE reader returns
  errors instead of raising.
- **`config/2` is defined in both `Portal.Auth` and `Portal.Gateway`.** Move it
  to a shared module if a third module needs it.
- **Sessions are in memory.** A restart signs everyone out, and a session ends
  with its access token.

To try the pieces by hand, run `iex -S mix` in this directory, for example
`Portal.SessionStore.put(%{username: "x"}, 60)` then `Portal.SessionStore.get(id)`,
or `Portal.Gateway.SSE.parse("", "event: a\ndata: {}\n\n")`.

## Tests

`mix test`, or `mix precommit` (also checks formatting and warnings). The
gateway client uses `Req.Test` stubs; the event stream is also tested against a
real local HTTP server streaming events. `ConnTest` skips CSRF checks unless a
test turns them on (see `auth_controller_test.exs`). The successful login
callback needs a real provider and is checked by hand against the dev Keycloak.

## Security notes

- The access token stays on the server; the session id is renewed at login.
- `state` is checked before any token exchange; `oidcc` validates signature,
  `iss`, `aud` and `nonce`.
- Tokens, codes and claims are never logged.
- Per-user filtering of what users see is an application-level control. The API
  server does not check `spec.requester` or `decision.approver` against the
  caller (see the ADR's "Demo security posture").
