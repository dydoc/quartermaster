# Elixir/Phoenix feasibility for Web App k8s + OIDC duties

Ticket: quartermaster-14e.1. Date: 2026-12-02. No recommendation (by request).

## Scope and method

Question: per Web App duty (SSR portal, informer cache, writes as logged-in user, OIDC login), what do mature Elixir libs support, and what gaps exist? Dev target: k3d (k3s 1.35) API server trusting Keycloak as OIDC issuer; user OIDC ID token used as bearer token.

Primary sources only: library source on GitHub (default branch as of 2026-12-02, plus the published hex tarball where noted), hexdocs, Kubernetes docs/source. Nothing was run against a cluster. Claims marked **[read]** come from reading source. Claims marked **[inferred]** are my reading of how pieces compose and are untested.

Libraries and versions examined (hex.pm API / mix.exs):

| Lib | Hex version | Source |
|---|---|---|
| `k8s` (the "k" in the ticket; hex package `k` does not exist) | 2.8.0 | https://github.com/coryodaniel/k8s |
| `bonny` | 1.5.0 | https://github.com/coryodaniel/bonny |
| `kubereq` | 0.4.5 (HEAD mix.exs says 0.4.4) | https://github.com/mruoss/kubereq |
| `openid_connect` | 1.0.1 | https://github.com/DockYard/openid_connect |
| `assent` | 0.4.0 | https://github.com/pow-auth/assent |
| `oidcc` | 3.9.2 | https://github.com/erlef/oidcc |
| `oidcc_plug` | 0.5.2 (HEAD mix.exs 0.5.3) | https://github.com/erlef/oidcc_plug |

No library examined contains an informer/indexer cache: grep for `:ets`, `Cachex`, `:persistent_term` in `k8s/lib`, `kubereq/lib`, `bonny/lib` returns no matches **[read]**. (`bonny/lib/bonny/event_recorder.ex` uses ETS/Agent only for event dedup.)

## Kubernetes server-side facts the duties depend on

- List+watch contract: on `410 Gone`, client must clear cache, re-list, restart watch from the new `resourceVersion`. Etcd3 keeps ~5 min of history by default. https://github.com/kubernetes/website/blob/main/content/en/docs/reference/using-api/api-concepts.md (sections "Efficient detection of changes", "410 Gone responses"). Go analogue: `Reflector` in `client-go/tools/cache`.
- Bookmarks: opt in with `allowWatchBookmarks=true`; server may send none; bookmark carries latest `resourceVersion` (same doc, "Watch bookmarks").
- Streaming lists (`sendInitialEvents=true` + `resourceVersionMatch=NotOlderThan`, initial state delivered as ADDED then a BOOKMARK): feature gate `WatchList` is Beta, default true from 1.34 in `release-1.35` source. https://github.com/kubernetes/kubernetes/blob/release-1.35/pkg/features/kube_features.go (entry `WatchList`). Doc: same api-concepts page, "Streaming lists".
- OIDC bearer: client sends the `id_token` as `Authorization: Bearer`; API server checks signature and expiry, does not call the IdP; groups come from `--oidc-groups-claim` (default `groups`, must be array of strings), prefix `--oidc-groups-prefix`. The API server does not refresh tokens; expiry is the client's problem. https://github.com/kubernetes/website/blob/main/content/en/docs/reference/access-authn-authz/authentication.md ("OpenID Connect Tokens"). Structured `AuthenticationConfiguration` is the alternative to `--oidc-*` flags (same doc).
- Status subresource and cluster-scoped reads are plain REST (`.../name/status`, `/apis/g/v/plural[/name]`); RBAC on `resource/status` is separate from the main resource (Kubernetes RBAC docs; not re-verified here).

## Capability table

Legend: Yes = documented/implemented in source; Partial = exists with caveats listed under Gaps; No = not present in source; n/a = out of the library's scope.

### Duties 1-4 (Kubernetes clients)

| Duty | `k8s` 2.8.0 | `kubereq` 0.4.x | `bonny` 1.5.0 |
|---|---|---|---|
| 1a. Cache (store + index + query) | No | No | No |
| 1b. Watch stream with `resourceVersion` tracking | Partial. `K8s.Client.Runner.Stream.Watch` lists once to get rv, then watches; rv updated per event and per BOOKMARK | Partial. `Kubereq.Watcher` (GenServer) / `Kubereq.watch` (stream); rv tracking is broken (see G2) | Delegates to `k8s` (`K8s.Client.stream`) |
| 1c. Bookmarks | Yes. Sets `allowWatchBookmarks=true`; BOOKMARK updates rv, is not emitted | Partial. Sets `allowWatchBookmarks=1`; BOOKMARK ignored (rv not updated) | via `k8s` |
| 1d. Relist on 410 | Partial. HTTP 410 and `ERROR`-event code 410 both reset rv and re-list; but only to get a new rv (see G1) | No. No 410 handling | via `k8s` |
| 1e. Initial list delivered to consumer | No. List response used only for its rv, items discarded | No (same pattern in `connect/3`) | No in watch path; periodic `Reconciler` lists separately |
| 1f. Streaming-list (`sendInitialEvents`) | No (grep) | No | No |
| 1g. Label-selector queries on list/watch (server-side) | Yes. `K8s.Selector`, `K8s.Operation.put_selector/2` | Yes. `:label_selectors`, `:field_selectors` opts incl. set-based | via `k8s` |
| 1h. Client-side query over cached objects | No (`K8s.Selector.match_labels?/2` can match one resource in memory) | No | No |
| 2. Per-request bearer token | Yes. `%K8s.Conn{}` is a plain struct passed to each call; `K8s.Conn.Auth.Token` produces `Authorization: Bearer`. Docs describe building conns programmatically for "multi-tenant" use. Caveat G4 | Partial **[inferred]**. Auth step reads token from kubeconfig user (`"token"`); Req's `auth: {:bearer, t}` option is the mechanism. Per-request kubeconfig struct can be built (`Kubereq.Kubeconfig.new!/1`). Not documented as a per-request pattern | No. Single global conn via `config :bonny, get_conn: {M, :f, args}` |
| 3. Status subresource patch | Yes. `K8s.Client.patch(api, "kind/status"...)`, `K8s.Client.apply/...` with `"pods/status"`-style subresource; patch types merge, strategic, json, apply (`K8s.Operation` content types) | Yes. `Kubereq.merge_patch/json_patch/apply/update` with `subresource: "status"` | Yes but operator-scoped (`Bonny.Pluggable.ApplyStatus`, uses global conn) |
| 4a. Read cluster-scoped CR | Yes (discovery reports `namespaced: false`; get without namespace) | Yes. Discovery builds `/apis/g/v/plural/:name` for non-namespaced | via `k8s` |
| 4b. List CRs (all namespaces, selectors) | Yes. `K8s.Client.list(..., namespace: :all)`; `stream` chunks via `list_request.ex` | Yes. `Kubereq.list/3`, auto-paginates in `list!` | via `k8s` |
| CRD kinds / discovery | Yes. Runtime HTTP discovery (`K8s.Discovery.Driver.HTTP`, `cache: true` opt shown in connections guide) | Partial. Built-in path table for core kinds; CRDs discovered with a `GET /apis/<gv>` per resolution; no cache seen in source | via `k8s` |

### Duty 5 (OIDC auth-code flow)

| Capability | `openid_connect` 1.0.1 | `assent` 0.4.0 (`Assent.Strategy.OIDC`) | `oidcc` 3.9.2 + `oidcc_plug` 0.5.x |
|---|---|---|---|
| Discovery document + JWKS caching | Yes. `OpenIDConnect.Document.Cache`, TTL = min(refresh, max-age) | Fetches openid-configuration per call unless `:openid_configuration` supplied; no cache seen **[read]** | Yes. `Oidcc.ProviderConfiguration.Worker` with backoff and refresh; JWKS refresh on unknown kid |
| Auth URL generation | Yes. `authorization_uri/3`; caller supplies `state` and any extra params | Yes. returns `session_params` (state, optionally nonce, code_verifier) | Yes. `Oidcc.Plug.Authorize` generates state, nonce, PKCE verifier and writes them to Plug session (`"Oidcc.Plug.Authorize"` key) |
| State/CSRF check | Caller does it (docs show pattern) | Yes (`session_params` state compared in callback) | Yes (`check_state`) plus optional peer-IP and user-agent binding |
| Nonce | No (no `nonce` anywhere in lib or README) | Yes (`:nonce` option; checked in ID token) | Yes (always generated, validated) |
| PKCE | No (no mention) | Yes via inherited `OAuth2` option `:code_verifier: true` | Yes (always generated; `require_pkce` option) |
| Code-to-token exchange | Yes `fetch_tokens/2` | Yes `callback/2` | Yes `Oidcc.Token.retrieve/3`, `retrieve_with_refresh/3`; `Oidcc.Plug.AuthorizationCallback` |
| ID token validation (sig, iss, aud, exp) | Yes `verify/3` (no nonce check) | Yes (`validate_id_token/2`; `:id_token_ttl_seconds` optional) | Yes |
| Custom claim (`groups`) access | Yes. `verify/3` returns full claims map **[read]** | Yes. `fetch_user/2` returns claims minus `iss aud exp iat nonce ...`; `groups` is not excluded **[read]** | Yes. `Oidcc.Token.Id.claims` is the full claims map; userinfo via `Oidcc.Plug.LoadUserinfo` |
| Refresh token grant | Yes. `fetch_tokens/2` with `grant_type: "refresh_token"` (doc section) | Yes. `OIDC/OAuth2.refresh_access_token/3` | Yes. `Oidcc.Token.refresh/3`, `retrieve_with_refresh/3`. No plug that refreshes automatically (grep of `oidcc_plug/lib` finds only JWKS refresh) |
| RP-initiated logout | Yes. `end_session_uri/2` | Not seen | Yes. `Oidcc.Logout` |
| Plug integration | None (examples only) | None (README shows hand-written plug/controller) | Yes. Authorize, AuthorizationCallback, RequireAuthorization, ExtractAuthorization, ValidateJwtToken, IntrospectToken, LoadUserinfo |
| Keycloak named as supported | Yes (moduledoc list) | No Keycloak strategy (generic OIDC; strategies exist for Auth0, Azure AD, Zitadel, ...) | Generic OIDC (no vendor list seen) |

## Gaps and risks

### Kubernetes side

- **G1. Relist on 410 does not replay state (`k8s`, hence `bonny`).** `Watch.reduce({:status, 410}, ...)` and the `ERROR`/410 object path set rv to nil and call `get_resource_version`, which lists and keeps only `metadata.resourceVersion`. Objects created/changed/deleted in the gap are never emitted. A consumer that wants a coherent cache must run its own list, diff against its store, then watch. Source: https://github.com/coryodaniel/k8s/blob/develop/lib/k8s/client/runner/stream/watch.ex (lines ~54-58, 131-140, 157-168, 208-221). `{:ok, stream} = do_resource(...)` on the 410 path also pattern-matches, so a failed re-list raises inside the stream.
- **G2. `kubereq` watcher resource-version tracking is broken.** `handle_chunk({:data, ...})` writes `event["object"]["metdata"]["resourceVersion"]` (typo `metdata`), so `state.resource_version` becomes `nil` after every event. Present in HEAD and in the published 0.4.5 tarball (https://repo.hex.pm/tarballs/kubereq-0.4.5.tar, `lib/kubereq/watcher.ex` line 328). On `:done` reconnect, `connect/3` is called without `:resource_version`, so it re-lists to get a fresh rv (events in between are lost). BOOKMARK is matched and dropped. No 410 handling. Docs/typespec say `:created` while the code emits `:added` (docstring vs `handle_event/2`). Source: https://github.com/mruoss/kubereq/blob/main/lib/kubereq/watcher.ex.
- **G3. No cache or indexer in any Elixir lib examined.** A Web App needs its own store (ETS/GenServer/Registry), its own relist-diff-resync, initial-sync gating ("has synced" before serving), and label/field indexing. `K8s.Selector.match_labels?/2` and `Kubereq.Step.LabelSelector` help only for single-object matching or server-side filtering respectively. Neither lib implements `sendInitialEvents` streaming lists (available server-side as Beta/default-on in 1.35).
- **G4. Per-request auth and connection cost.** `k8s`: the conn struct carries auth, so per-user conns are cheap to construct, but `from_file/from_string` parse YAML and `K8s.Conn` holds `discovery_driver`/`discovery_opts`; discovery results are only cached if `discovery_opts: [cache: true]` is set (shown in `guides/connections.md`); behaviour with many short-lived conns (cache key, TLS/pool reuse) was not examined. The `K8s.Conn.Auth.ServiceAccountWorker` and `ExecWorker` modules exist for refreshing credentials, but nothing for user tokens. `kubereq`: per-user auth is not a documented pattern; it relies on `Req`'s `auth:` option, and the `Auth` step's behaviour when both kubeconfig user and request-level `auth:` are present is untested here.
- **G5. Identity of the cache.** The shared cache watch cannot run with a logged-in user's short-lived ID token. It needs a service credential (e.g. `K8s.Conn.from_service_account`, token file) with its own RBAC, separate from per-user writes. This is architecture, not library, but all libs treat "the conn" as one identity per stream.
- **G6. Token lifetime vs long-lived watches.** API server validates `exp` at request time; a watch started with a user token is not the use-case, and the writes path needs a valid ID token at call time (access to `id_token`, not `access_token`; the apiserver doc says use `id_token`). Refresh is the web app's job (see OIDC gaps). The apiserver audience must equal the Keycloak client the Web App logs in with (`--oidc-client-id` / `AuthenticationConfiguration` audiences), else Keycloak needs an audience mapper (Keycloak docs not examined in this note).
- **G7. `bonny` is an operator framework.** It owns CRD manifest generation, leader election (Lease), reconcile loops, and a single global conn (`Bonny.Config.conn/0`). It adds no cache or per-request auth; it is relevant only as a consumer of `k8s`' watch (and inherits G1). Source: https://github.com/coryodaniel/bonny/blob/master/lib/bonny/server/watcher.ex, https://github.com/coryodaniel/bonny/blob/master/lib/bonny/config.ex.
- **G8. Maintenance signals.** `k8s` 2.8.0 released 2025-10-11 (CHANGELOG); `kubereq` 0.4.5 on hex 2026-08-07; `bonny` 1.5.0 2026-03-10. `k8s` depends on `mint`-based HTTP provider; `kubereq` pins `{:req, "~> 0.7.0"}` per mix.exs at HEAD (compatibility with the Req version a Phoenix app resolves was not checked).

### OIDC side

- **G9. `openid_connect` lacks nonce and PKCE.** No occurrence in lib or README; `authorization_uri/3` accepts arbitrary params so a caller could add `nonce`/`code_challenge` by hand, but `verify/3` does not check nonce and `fetch_tokens/2` has no verifier param documented **[read]**. Everything session-related (state, replay) is the caller's job.
- **G10. `assent` 0.4.0 is new and breaking.** Requires Elixir 1.18 / OTP 26; renamed exceptions; signed userinfo now requires `:userinfo_signed_response_alg` (CHANGELOG v0.4.0, 2026-11-07). No built-in Keycloak strategy (generic OIDC works). No Plug helpers; session handling is hand-written (README pattern). Discovery document not cached by the strategy.
- **G11. `oidcc_plug` stores flow state in the Plug session and enforces peer-IP / user-agent binding options.** Behind proxies or load balancers the peer-IP check can fail (options exist to disable; defaults not captured here). Refresh is not automated: the app must call `Oidcc.Token.refresh/3` (passing the stored `Oidcc.Token`) and store results. Token storage in session: `Plug.Session.COOKIE` signs and encrypts but is size-limited by browsers; `Plug.Session.ETS` docs say not to use it in production without cleanup (https://github.com/elixir-plug/plug/blob/main/lib/plug/session/ets.ex). Server-side session store would be custom.
- **G12. Keycloak `groups` claim is a server config matter.** All three OIDC libs expose arbitrary claims, but none of them adds a Keycloak group-membership mapper; the token must be configured at Keycloak to carry `groups` (array of strings, as the apiserver requires) in the ID token, not only the access token (the apiserver validates the ID token). Keycloak docs not examined in this note.
- **G13. No library covers "OIDC session + k8s token refresh" glue.** Needed: store `id_token`/`refresh_token` per session, refresh near `exp`, then build the per-request conn. No lib examined provides this; `oidcc` and `assent` provide the refresh primitive only.

## Sources

Kubernetes
- api-concepts: https://github.com/kubernetes/website/blob/main/content/en/docs/reference/using-api/api-concepts.md
- authentication (OIDC): https://github.com/kubernetes/website/blob/main/content/en/docs/reference/access-authn-authz/authentication.md
- WatchList gate (1.35): https://github.com/kubernetes/kubernetes/blob/release-1.35/pkg/features/kube_features.go

k8s: https://hexdocs.pm/k8s ; `lib/k8s/client/runner/stream/watch.ex`, `lib/k8s/conn.ex`, `lib/k8s/conn/auth/token.ex`, `lib/k8s/operation.ex`, `lib/k8s/selector.ex`, `guides/connections.md`, `guides/discovery.md`, `guides/advanced.md` under https://github.com/coryodaniel/k8s/tree/develop

kubereq: https://hexdocs.pm/kubereq ; `lib/kubereq.ex`, `lib/kubereq/watcher.ex`, `lib/kubereq/step/{auth,operation,label_selector}.ex`, `lib/kubereq/discovery.ex` under https://github.com/mruoss/kubereq/tree/main

bonny: https://hexdocs.pm/bonny ; `lib/bonny/server/watcher.ex`, `lib/bonny/config.ex`, `lib/bonny/operator.ex`, `CHANGELOG.md` under https://github.com/coryodaniel/bonny/tree/master

openid_connect: https://hexdocs.pm/openid_connect ; `lib/openid_connect.ex`, `lib/openid_connect/document.ex` under https://github.com/DockYard/openid_connect

assent: https://hexdocs.pm/assent ; `lib/assent/strategies/oidc.ex`, `lib/assent/strategies/oauth2.ex`, `CHANGELOG.md` under https://github.com/pow-auth/assent

oidcc: https://hexdocs.pm/oidcc ; `src/oidcc_token.erl`, `src/oidcc_authorization.erl`, `lib/oidcc/token.ex` under https://github.com/erlef/oidcc ; oidcc_plug: https://hexdocs.pm/oidcc_plug ; `lib/oidcc/plug/{authorize,authorization_callback}.ex` under https://github.com/erlef/oidcc_plug

Plug sessions: https://github.com/elixir-plug/plug/blob/main/lib/plug/session/cookie.ex, https://github.com/elixir-plug/plug/blob/main/lib/plug/session/ets.ex

## Not verified (open)

- Behaviour against a live k3d + Keycloak: nothing was executed.
- `kubereq` per-request `auth:` override semantics (G4).
- `k8s` discovery cache keying with many short-lived conns (G4).
- Keycloak mapper config for `groups` and audience in ID token (G6, G12).
- RBAC rule format for `*/status` subresources (standard k8s docs, not re-fetched).
- `Plug.Session.COOKIE` practical size limit with ID+refresh tokens.
