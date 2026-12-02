# Web App stack options: Elixir gaps, Phoenix + Go link, all-in-one alternatives

Ticket: quartermaster-14e.1 (round 2). Date: 2026-12-02. Builds on `docs/research/elixir-phoenix-k8s-feasibility.md` (round 1). **No recommendation**: the decision belongs to quartermaster-14e.2.

## Scope, method, legend

Web App duties (from `design/resource_portal_c4_container.adoc`, `design/resource_portal_c4_component.adoc`):

- D1. Informer-like cache of `ResourceRequest` + `ProvisionedResource`, own service account, label-selector queries (`portal.example.com/created-by-request`, `.../last-updated-by-request`), single-active-request check on `targetRef` UID, per-user filtering in app code.
- D2. Write `ResourceRequest` (create) as the logged-in user; the API server calls the admission webhook synchronously and the denial message must reach the user.
- D3. Patch `resourcerequests/status` (approval decisions) as the logged-in user.
- D4. Read `ResourceCatalogue` (cluster-scoped, direct, not cached); read Rancher cluster objects (prod only; labels for `teamLabel`).
- D5. OIDC auth-code flow with groups claim; session cookie; per-request identity.
- D6. SSR HTML (no SPA).

Dev target: k3d (k3s 1.35) trusting Keycloak; no Rancher. Team: 2 people for 2 days; the BE person writes the Approval Controller in Go/controller-runtime.

Primary sources only: shallow clones of upstream default branches on 2026-12-02 (paths below are relative to each repo), Kubernetes docs (`kubernetes/website`), k3d docs. Nothing was run against a cluster.

- **[read]** = read in source/docs (path given).
- **[inferred]** = my reading of how pieces compose, or an effort estimate; untested.

Versions examined: `k8s` (Elixir) as in round 1 (2.8.0); `kubereq` 0.4.x; client-go `v0.38.0-beta.0`; controller-runtime default branch (2026-11-26, go.mod `go 1.27.0`); go-oidc (2026-09-01); zitadel/oidc (2026-12-01); templ (2026-11-12); kube-rs 5.2.0 (workspace `Cargo.toml`); openidconnect-rs 4.1.0; `@kubernetes/client-node` 3.0.0; `openid-client` 6.9.1; `elixir-grpc/grpc` 1.1.0; Req default branch `0.8.0-rc.0`.

## Corrections to round 1

- **Groups claim has no default.** Round 1 said `--oidc-groups-claim` defaults to `groups`. The Kubernetes doc says "No default" (`content/en/docs/reference/access-authn-authz/authentication.md`, `--oidc-groups-claim`). [read] The claim name must be configured on the API server (flag or `AuthenticationConfiguration`).
- **Default signing algorithm is RS512.** Same doc, `--oidc-signing-algs`: "Default is `RS512`". [read] Keycloak commonly signs RS256, so the k3s API server needs `--oidc-signing-algs=RS256` (or the equivalent in structured config) [inferred for Keycloak default; not checked in Keycloak docs]. This affects every stack, including Go.
- **Issuer must be `https`.** Same doc, `--oidc-issuer-url`: "The URL scheme **must** be `https`". [read] k3d wiring must give the API server a TLS-trusted Keycloak URL (`--oidc-ca-file`). k3d passes API-server flags via `--k3s-arg '--kube-apiserver-arg=...@server:*'` (`docs/faq/faq.md` in k3d). [read]
- **`discovery_opts: [cache: true]` is not implemented in `k8s` 2.8.0.** `guides/connections.md` shows it, but `lib/k8s/discovery/driver/http.ex` ignores `opts` (`_opts \\ []`), `lib/k8s/discovery/resource_finder.ex` calls `conn.discovery_driver.resources(api_version, conn)` without opts, and `grep -rn ":ets\|cache" lib` finds no discovery cache. [read] Consequence: every `K8s.Client.run/stream` call performs one extra `GET /api/<v>` or `/apis/<g>/<v>` (`lib/k8s/discovery.ex` `url_for/2` -> `ResourceFinder.resource_name_for_kind/3`) before the real request. [read] `K8s.Discovery.Driver.File` (hard-coded resource list) or a custom driver module avoids it. [read; the avoidance is inferred]

## 1. Elixir: other gaps, ranked; minimal informer in OTP

### 1.1 Is the missing informer the only substantive gap?

No. The informer is the largest single piece of code, but not the only item. Ranked by blocking effect on the Web App duties (blocker = duty cannot be met without new code of non-trivial size; friction = works with workaround).

| # | Gap | Duty | Effect | Evidence |
|---|---|---|---|---|
| 1 | No informer/cache/index in any lib; `k8s` watch never delivers initial list, drops events across a 410 relist, hides resourceVersion from the consumer | D1 | **Blocker** (own code, see 1.2) | Round 1 G1-G3; `lib/k8s/client/runner/stream/watch.ex` `reduce({:status, 410}, ...)` [read] |
| 2 | Token lifecycle glue: no lib stores `id_token`/`refresh_token` per session, refreshes before `exp`, and builds the per-request `%K8s.Conn{auth: %K8s.Conn.Auth.Token{token: t}}`. The API server never refreshes (authn doc "OpenID Connect Tokens") | D2, D3, D5 | **Blocker-sized** (small code, but required for correctness; also needs a server-side session store because cookie sessions are size-limited, round 1 G11) | Round 1 G13, G11; `lib/k8s/conn/auth/token.ex` [read] |
| 3 | Long-lived watch has no client-side stall detection: no `timeout` handling in the Mint adapter (`grep -rn timeout lib` shows only `wait.ex`, exec auth, a registry call timeout). client-go instead sets a randomized 5-10 min server-side `timeoutSeconds` on watches (`tools/cache/reflector.go` `defaultMinWatchTimeout = 5 * time.Minute`, max = 2x). | D1 | Friction: a half-open TCP connection can leave the cache stale silently. Workaround: pass `timeoutSeconds` as a query param (params pass through `http_opts`, see `watch.ex` `put_in([:params, :allowWatchBookmarks], true)`) plus a stall watchdog. [read for facts; workaround inferred] | |
| 4 | Discovery not cached (correction above): +1 round trip per call | D2-D4 | Friction/perf: doubles request count on write and catalogue reads. Does not affect the cache (reads are ETS). Fixable by `Driver.File` or custom driver | see Corrections [read] |
| 5 | No typed API for the CRDs; objects are string-keyed maps. The controller's Go types (`api/` package) cannot be shared; schema drift between Go controller and Elixir web app is caught only at runtime | D1-D3 | Friction. Same applies to any non-Go stack | [inferred] (no codegen in `k8s`/`kubereq`, `grep` of repo trees shows none) |
| 6 | `teamLabel` resolution logic (Approver Resolver) must be reimplemented in Elixir; the design says webhook and Web App import the same Go package (`resource_portal_c4_component.adoc`, Cluster Verifier). The resolver reads a label from the Rancher cluster object, checks a `values` allowlist, applies `groupClaimTemplate` | D4 | Friction; the logic is small but duplicated, and the webhook (Go) would verify the Elixir output (a mismatch means rejected submissions) | design doc [read]; effort [inferred] |
| 7 | Admission denial surfaced as `K8s.Client.APIError{message, reason}` only; `details`, `code` are dropped (`lib/k8s/client/api_error.ex`) | D2 | Friction: the webhook message arrives in `message` [read]; status code is lost | [read] |
| 8 | Connection reuse across users is fine: the Mint pool key is `{scheme, host, port, ssl_opts}` (`connection_registry.ex` `connection_args/2`) and the bearer token is a request header (`Auth.Token` -> `Authorization: Bearer`), so per-user tokens share pooled sockets | D2, D3 | Not a gap. Pool is poolboy size 10, overflow 20 (`@poolboy_config`) [read] | |
| 9 | `kubereq` pins `{:req, "~> 0.7.0"}` (`mix.exs`); Req's default branch is `0.8.0-rc.0`. `~> 0.7.0` excludes 0.8.x | all if kubereq used | Dependency friction only if the Phoenix app needs a newer Req. `k8s` does not depend on Req (`mint`, `poolboy`, `jason`, `yaml_elixir`, `telemetry`). Compatibility with the Req a given Phoenix release resolves was not checked | [read] |
| 10 | OIDC: nonce/PKCE/state exist in `oidcc_plug`; Keycloak config (groups claim, audience, `RS256`) is server-side | D5 | Not an Elixir gap; setup cost applies to all stacks | Round 1 G9-G12; Corrections above |

Things that are not gaps in Elixir: SSR/templating (Phoenix controllers + HEEx are first-party), status-subresource patch, cluster-scoped reads, label-selector list (server-side), `Path.join(conn.url, path)` in `url_for` allows a path-prefixed proxy URL (e.g. Rancher `/k8s/clusters/<id>`) [read: `lib/k8s/discovery.ex`; Rancher behaviour not examined].

### 1.2 What a minimal informer needs in OTP, and what is reusable

Reference contract (client-go): Reflector = list, `Replace` the store with the list, watch from the list's resourceVersion with `AllowWatchBookmarks`, relist when the error is "expired"/410 (`tools/cache/reflector.go` lines ~598, ~857, ~1158-1160; `store.go` `Replace`), exponential backoff capped 30-60 s (`reflector.go` constants near line 60). `HasSynced` gates readers (`controller.go`). Resync in client-go only replays local-store objects to handlers and does not touch the API server (`shared_informer.go` lines ~160-163). [read] So a Web App that does not need periodic handler replays needs **no resync**; "relist on error/410" is the only authoritative refresh. [inferred]

Minimal OTP design (one supervised subtree per kind; two kinds):

| Piece | OTP shape | Notes | Reusable? |
|---|---|---|---|
| Service-account conn | `K8s.Conn.from_service_account/0` at boot | token file path read by lib (`conn.ex` `from_service_account/1-2`) [read]; `Auth` providers cache and refresh (CHANGELOG #302) [read] | `k8s`: yes |
| Initial list | One `K8s.Client.run(conn, K8s.Client.list(...))` (full body incl. `metadata.resourceVersion`), or paged via `limit`/`continue` | Do **not** use `K8s.Client.stream` for lists: `Stream.ListRequest` emits items only and drops the list resourceVersion (`list_request.ex` `next_item/1`) [read] | `k8s`: yes for the HTTP call + discovery + JSON; paging loop is ~15 lines of own code [inferred] |
| Watch request + chunk decoding | `K8s.Client.Runner.Base.stream/3` with params `watch=1, resourceVersion=<list rv>, allowWatchBookmarks=true, timeoutSeconds=N`, then `HTTPStream.transform_to_lines/1 |> decode_json_objects/1` (public functions with docs in `lib/k8s/client/http_stream.ex`) | Re-implements the ~60-line `reduce` of `Stream.Watch` but returns the events and keeps rv in own state | `k8s`: yes for transport (Mint, TLS, chunked lines, JSON). The `Stream.Watch` logic itself is not reusable (G1) |
| Reflector process | GenServer owning a linked Task that runs the blocking stream and sends `{:event, e}` messages; state machine `listing -> watching -> backoff -> listing`; on `410` (HTTP status or in-stream `ERROR` object with `code` 410) or any stream error go to `listing`; backoff with jitter | ~150-250 lines [inferred] | no lib |
| Store | ETS `:set`, `read_concurrency: true`, keyed by `{namespace, name}` or UID; values are decoded maps | Relist: build the new key set, upsert all, delete the keys not in the list (emits synthetic deletes), then mark synced. Atomic table swap is the alternative | no lib |
| Label index | Second ETS `:bag` of `{{label_key, label_value}, store_key}` maintained on upsert/delete; queries for `created-by-request` / `last-updated-by-request` = one `:ets.lookup`. Generic selectors: filter `:ets.tab2list` with `K8s.Selector.match_labels?/2` (single-object, in memory) | Only 2 label keys are used by the design, so a fixed index is enough [inferred]; `targetRef` UID lookup (single-active-request check) is one more index | `K8s.Selector` partly [read] |
| Synced gate | `persistent_term`/ETS flag set after first successful list; `wait_synced/1` for the readiness probe and for handlers | Equivalent of `WaitForCacheSync` | no lib |
| Fan-out (optional) | `Phoenix.PubSub.broadcast` on each applied event, for LiveView-style push | Not required for SSR page loads [inferred] | Phoenix: yes |
| Tests | Fake API (Bypass/Plug) emitting ADDED/MODIFIED/DELETED/BOOKMARK/410 sequences; one live check on k3d | | |

Effort estimate [inferred, not measured]: reflector + store + index + synced gate about 4-6 focused hours for a person who knows OTP, plus 2-3 hours for the 410/error-path tests and a live check against k3d. Items already exercised in client-go but easy to omit: pagination, bookmark rv updates, in-stream 410 `ERROR` events, relist-then-delete diffing, backoff reset, `timeoutSeconds`.

Not needed for the stated duties [inferred]: DeltaFIFO, shared-handler registration, resync replay, generic multi-index API, `sendInitialEvents` streaming lists (server-side Beta, default-on in 1.35 per round 1; no Elixir lib sends it, `grep` finds nothing, and plain list+watch works).

## 2. Phoenix + thin Go service

Premise: Phoenix keeps D5/D6 (login, sessions, SSR); a Go process (client-go or controller-runtime `cluster.Cluster`) owns D1-D4 against the API server. The data flowing across the link: cache reads (list/get by label/UID), catalogue reads, writes (create `ResourceRequest`, patch status), plus optional change notifications.

### 2.1 Link shapes

| Shape | Mechanism | Facts | 2-day cost drivers |
|---|---|---|---|
| A. HTTP/JSON request-response | Go `net/http` handlers; Phoenix uses `Req` (or Finch) | Req default branch has `into: :self`/`IO.stream` streaming (`lib/req.ex` doc examples) [read]. JSON maps map 1:1 to the k8s objects (Go side can pass `unstructured` or typed objects through) [inferred] | Define ~6-8 endpoints and JSON error mapping. No codegen. Lowest ceremony [inferred] |
| B. HTTP + SSE (or chunked JSON lines) for change notification | Go `http.Flusher` stream of events from informer handlers; Phoenix consumes with Req `into: :self` or `Req.stream/4` and re-broadcasts via PubSub | Only needed if pages push live updates; the design says pages read from the cache on load ("no polling") (`resource_portal_c4_container.adoc`, Web Application) [read]. So SSE is optional [inferred] | Reconnect/backoff in the Phoenix consumer; extra process in the Phoenix tree |
| C. gRPC | `.proto` + codegen both sides; `elixir-grpc/grpc` 1.1.0 supports unary and streaming RPCs, interceptors, TLS; default adapter Gun, Mint adapter available; `headers: [{"authorization", "Bearer ..."}]` can be set at connect time (`grpc/README.md`) [read] | Needs `protoc` plugins on both sides (Go: protoc-gen-go-grpc; Elixir: protobuf plugin), generated-code build steps, and mapping of CRD JSON into proto (or `google.protobuf.Struct`) [inferred]. Heaviest option for 2 days |
| D. Thin Go "proxy" (reverse proxy, no logic) | Go forwards reads from its cache and writes straight to the API server | Same as A from Phoenix's view | |
| E. WebSocket | Not examined as a library fact; Phoenix client side would need a WS client lib | Skipped | |

### 2.2 Identity pass-through for writes (D2, D3)

Facts:

- The API server accepts the OIDC **ID token** as the bearer token, validates signature and expiry, does not contact the IdP, and does not refresh (authn doc, "OpenID Connect Tokens"). [read] So whatever process makes the write needs the user's current ID token.
- In Go, `rest.Config{BearerToken: ...}` is a per-config field (`client-go/rest/config.go` line ~76), `rest.CopyConfig` copies a config (line ~681), and `rest.AnonymousClientConfig` strips credentials (line ~653). [read] controller-runtime `client.New(config, Options{HTTPClient, Mapper})` accepts a pre-built `Mapper`/`HTTPClient`, so a per-request client can reuse the shared REST mapper instead of re-running discovery (`pkg/client/client.go` lines ~47-54, ~188-204: it builds a dynamic mapper only `if options.Mapper == nil`). [read]
- Impersonation alternative: Go calls with its own credentials plus `Impersonate-User`/`Impersonate-Group` headers; the API server authenticates the caller, requires it to hold impersonate privileges, then evaluates RBAC as the impersonated user (`user-impersonation.md`). [read] Client-go exposes this as `rest.Config.Impersonate` (line ~84). [read] Consequence: the Go service holds `impersonate` verbs on users/groups (a standing power to act as anyone), and the audit log records both identities (impersonation doc, audit section not re-read) [inferred]. The design instead wants user-identity writes so the API server's own RBAC + admission see the real user (`resource_portal_c4_container.adoc`, Dual identity). With token forwarding the Go service gains no impersonation power. [inferred]

Link-level options for carrying the identity:

| Option | How | Facts / caveats |
|---|---|---|
| Forward ID token in `Authorization: Bearer` on every Phoenix->Go call | Phoenix reads the (refreshed) ID token from the session and sets the header; Go builds a per-request `rest.Config` with `BearerToken` and calls the API server | The API server does all validation, so Go does not need to validate the JWT to write [inferred]. Go still needs to know the user for **cache filtering** (`spec.requester`, approver eligibility via `resolvedUsers`/`resolvedGroups`); either Phoenix passes `user`/`groups` as parameters (trusts Phoenix) or Go parses the JWT claims (needs verification with go-oidc against the same issuer, otherwise forged claims reach the filter). The link must be authenticated (shared secret/mTLS/NetworkPolicy), else any in-cluster caller can submit arbitrary claims for the filter. [inferred] |
| Phoenix passes only the token; Go verifies it (go-oidc `Verifier.Verify`) and derives user/groups | Go is the single place for filtering | `Verify` checks signature/iss/aud/exp; it does not check nonce, caller's job (`go-oidc/oidc/verify.go` line ~183) [read] (nonce is irrelevant for a forwarded token [inferred]). Adds an OIDC dependency to the Go service |
| Impersonation by Go service SA | Phoenix sends `user`, `groups`; Go sets `Impersonate-*` | See above: standing impersonate privilege; the `ResourceRequest Status Policy` / webhook see the impersonated user (the webhook reads `AdmissionReview.Request.UserInfo.Username`, `resource_portal_c4_component.adoc`) [read for design, behaviour of userInfo under impersonation not verified] |

Token refresh stays in Phoenix (oidcc `Oidcc.Token.refresh/3`, round 1) in all variants. The Go service never sees a refresh token if only the ID token is forwarded. [inferred]

### 2.3 What the link adds to the 2-day plan

All [inferred] unless marked.

| Driver | Detail |
|---|---|
| Second deployable | Go module (can share the controller's module/`api` types and the `teamLabel` package; separate `main`), Dockerfile, k8s Deployment + Service + ServiceAccount + RBAC (list/watch `resourcerequests`, `provisionedresources`, get/list `resourcecatalogues`; nothing user-write) |
| Image distribution to k3d | Build image, then `k3d image import` (k3d `docs/usage/importing_images.md`, `docs/usage/commands/k3d_image.md`) [read] or a k3d registry; or skip in-cluster for dev by running the Go binary on the host with the kubeconfig and Phoenix on the host (`host.k3d.internal` only helps containers reach the host, `docs/faq/faq.md`) [read] |
| Wiring | Phoenix needs the Go service URL (env/config), service discovery/DNS, timeouts, retries, error mapping (Go status -> Phoenix flash) |
| Contract | Written API (OpenAPI or `.proto`) agreed between FE and BE on day 1; with Elixir doing SSR the FE person depends on the Go endpoints being up (mock server or recorded fixtures needed to work in parallel) |
| Auth on the link | Shared secret or mTLS or NetworkPolicy-only; claim-trust decision (2.2) |
| Observability | Two log streams; a readiness gate in Go (`WaitForCacheSync` equivalent) that Phoenix must respect |
| Local dev loop | Two processes (`mix phx.server`, `go run`) plus Keycloak and k3d; two toolchains in CI |
| What it removes | The Elixir informer (section 1.2) and its tests, and the Elixir `teamLabel` duplicate; no Elixir k8s client lib is needed in Phoenix |
| What stays in Elixir | OIDC (oidcc/oidcc_plug), sessions, HEEx SSR, token refresh |

Open items not examined: Phoenix-side HTTP client behaviours under load; gRPC protobuf plugin versions for Elixir; whether Phoenix PubSub fan-out is needed by the UI at all.

## 3. All-in-one alternatives (SSR + OIDC + informer + per-request token)

Legend: Yes/Partial/No as in round 1. Rows are the Web App duties.

### 3.1 Go: client-go / controller-runtime cache + templ (or html/template) + htmx + OIDC lib

Libraries: controller-runtime `cluster.New` (no manager needed for a cache-only app) [read: `pkg/cluster/cluster.go` `New(config, opts...)`, `GetCache()`, `GetClient()`]; `templ`; htmx (JS, not examined); go-oidc or zitadel/oidc; a session library (not examined, see gaps).

| Duty | Capability | Source |
|---|---|---|
| D1 cache: list+watch, store, relist on 410 with backoff | Yes. Reflector: `AllowWatchBookmarks`, relist on `IsResourceExpired`/`IsGone`, exponential backoff, `Replace` of store on relist, `HasSynced` | `client-go/tools/cache/reflector.go`, `store.go`, `controller.go` [read] |
| D1 streaming list | Yes, transparent: `WatchListClient` feature Beta, default on from client version 1.35, GA 1.38 | `client-go/features/known_features.go` lines ~127, ~179-183 [read] |
| D1 label-selector queries on cache | Yes. Cache `List` honours `listOpts.LabelSelector` (client-side over the indexer) and `FieldSelector` via registered indexes (`IndexField`) | `controller-runtime/pkg/cache/internal/cache_reader.go` lines ~121-140; `cache.go` `Informers` interface [read] |
| D1 initial-sync gate | Yes `WaitForCacheSync`; `cluster.Start(ctx)` | `pkg/cache/cache_test.go` usage, `cache.Informers` [read] |
| D1 cache restricted to two kinds | Yes, informers are created lazily per kind requested; `ReaderFailOnMissingInformer` returns an error instead of starting an unplanned informer; `ByObject`, `DefaultLabelSelector` available | `pkg/cache/cache.go` lines ~131-155 [read] |
| D1 SA identity for the cache | Yes. `rest.InClusterConfig()`/kubeconfig; per-config credential | [read] `rest/config.go` |
| D2/D3 per-request user token | Yes. `rest.CopyConfig` + `BearerToken` + `client.New(cfg, Options{HTTPClient, Mapper})` (shared mapper avoids per-request discovery). Gap: building an `http.Client` per user means a separate TLS transport per config unless the transport is shared; client-go caches transports keyed by TLS config, and bearer token is applied by a round-tripper wrapper, so the underlying transport is reusable [inferred, not verified] | `pkg/client/client.go` lines ~47-54, ~188-204; `rest/config.go` ~76, ~681 [read] |
| D2/D3 status patch | Yes: `client.Status().Patch(...)` | [inferred from controller-runtime API; `client.go` has a status writer, not opened] |
| D2 admission denial text | Yes: errors are `*apierrors.StatusError` with `Status().Message`, `Reason`, `Code` | [inferred; `apimachinery/pkg/api/errors`, not opened] |
| D4 read `ResourceCatalogue` directly | Yes: `client.Options{Cache.DisableFor: [&ResourceCatalogue{}]}` or a separate non-cached `client.Reader` (`cluster.GetAPIReader()`) | `client.go` `CacheOptions.DisableFor` line ~92 [read] |
| D4 shared `teamLabel` package, controller types | Yes: same Go module as the controller and the webhook; typed `ResourceRequest` etc. | design doc "same shared Go package" [read] |
| D5 OIDC auth-code | go-oidc: provider discovery, `Verifier.Verify` (iss/aud/exp/sig), cached remote JWKS (`NewRemoteKeySet` "caches keys in memory"), `oidc.Nonce(...)` auth-URL option; **nonce is not verified by `Verify`** ("Verify does NOT do nonce validation"); state/PKCE are done with `golang.org/x/oauth2` (not examined) by hand. zitadel/oidc `pkg/client/rp`: `NewRelyingPartyOIDC`, `AuthURLHandler`, `CodeExchangeHandler`, `WithPKCE(cookieHandler)`, `RefreshTokens`, `EndSession`; the RP is OpenID-certified (basic + config profiles); `IDTokenClaims.Claims map[string]any` exposes `groups` | `go-oidc/oidc/verify.go` line ~183, `jwks.go` ~57; `oidc/pkg/client/rp/relying_party.go`; `oidc/README.md` lines ~11-17; `pkg/oidc/token.go` line ~150 [read] |
| D5 sessions | Gap: neither OIDC library provides a server-side session store; need a library or own cookie/session code (not examined). zitadel's `CookieHandler` is for flow state (state/PKCE), not for app sessions [read: `relying_party.go` `WithCookieHandler`]. Token refresh is a call (`RefreshTokens`); no automatic refresh middleware seen in `rp` listing | [read] |
| D6 SSR | `templ`: components compile to Go via `templ generate` (extra build step, `README.md`); `html/template` needs none; htmx is a script include. Live reload exists (`docs/docs/09-developer-tools/03-live-reload.md`) | [read] |

Go gaps and risks (not Elixir-comparable): (a) controller-runtime is a manager-oriented library; using only `cluster`/`cache` for a web server is supported by the API surface but is not its documented main use [inferred]; (b) the cache returns deep copies by default (`DefaultUnsafeDisableDeepCopy` option, `cache.go` line ~197), fine at this scale [read]; (c) the cache serves **all** objects the SA can see; per-user filtering is app code in every stack [design doc]; (d) go-oidc leaves nonce/PKCE/state to the caller; zitadel handles state and PKCE via cookie handler but is a larger API surface [read]; (e) Go toolchain versions are high (controller-runtime `go 1.27.0`, go-oidc `go 1.26.0`, zitadel `go 1.26.0`, templ `go 1.26.0` in `go.mod`) so one module with the controller is feasible only if the controller already targets the same Go [read; inferred].

### 3.2 Rust: kube-rs + axum-class framework + `openidconnect` crate

Not examined in this note: the web framework and the templating crate (askama/maud etc.); only kube-rs and `openidconnect` were read.

| Duty | Capability | Source |
|---|---|---|
| D1 cache | Yes. `kube-runtime` `watcher` + `reflector::Store`; `Store::wait_until_ready()`; `Store::get/state/find/state_filter/state_filter_selector` (label selector match, linear scan, no secondary index) | `kube-runtime/src/reflector/store.rs` lines ~273, ~295-416 [read] |
| D1 relist on 410 | Yes: `watcher.rs` handles `err.code == 410` and `403` in both list-watch and streaming states, with `Init/InitApply/InitDone` events and a test for a 410 before bookmark that drops partial objects | `kube-runtime/src/watcher.rs` lines ~669, ~748, test ~1431 [read] |
| D1 streaming list, bookmarks | Yes, opt-in `InitialListStrategy::StreamingList`; `bookmarks: bool` default (config) | `watcher.rs` lines ~239-245, ~299-301 [read] |
| D2/D3 per-request token | Partial/untested: `Config.auth_info.token: Option<SecretString>` (`kube-client/src/config/file_config.rs` line ~230) and `Client::try_from(Config)` build a client per config; `AuthInfo.impersonate`/`impersonate_groups` exist (`config/mod.rs` ~387-399, shown for a debug env var). Per-request client construction cost (TLS config, hyper client) not measured [inferred] |
| D4 | Yes: `Api<DynamicObject>` or typed `kube-derive` CRDs; shared types with the Go controller are not possible (Go controller types stay Go) [inferred] |
| D5 OIDC | `openidconnect` 4.1.0: auth-code + PKCE documented ("Getting started: Authorization Code Grant w/ PKCE"), `NonceVerifier`, `AdditionalClaims` trait to read custom claims such as `groups`; no session store | `openidconnect-rs/src/lib.rs`, `src/claims.rs` lines ~22-28 [read] |
| D6 SSR | Not examined |
| Team fit | The controller is Go; a Rust web app shares no code with it; two toolchains for a 2-person team [inferred] |

### 3.3 TypeScript/Node: `@kubernetes/client-node` + `openid-client` (+ SSR via Express/Hono/Next-class framework)

Framework not examined.

| Duty | Capability | Source |
|---|---|---|
| D1 cache | Yes. `makeInformer(kubeconfig, path, listFn, labelSelector?)` returns a `ListWatch` with `get(name, ns)` and `list(ns)`; callbacks add/update/delete/error/connect; exponential backoff modelled on client-go (init 800 ms, max 30 s, factor 2, jitter); 410 handling at `cache.ts` lines ~238 and ~361; relist replaces the store (`newObjectsMap`, lines ~395-416). Label selectors are server-side only; no secondary index (`list()` per namespace) | `src/cache.ts`, `src/informer.ts` [read] |
| D2/D3 per-request token | Yes by construction: `KubeConfig.loadFromOptions({clusters, users:[{name, token}], contexts, currentContext})` creates a per-user config (`config.ts` line ~427) [read]; connection reuse and cost not examined [inferred]. The package also has an OIDC auth provider for kubeconfig `oidc` users that refreshes via `openid-client` (`src/oidc_auth.ts`) [read] |
| D4 | Yes (generated typed clients for core API; CRDs via `CustomObjectsApi`, not opened) [inferred] |
| D5 OIDC | `openid-client` 6.9.1 (panva): `authorizationCodeGrant` takes `expectedState`, `expectedNonce`, PKCE verifier; discovery; refresh grant (`src/index.ts` ~1914-1918, ~3046-3054) [read]; session store not provided |
| D6 SSR | Not examined; JS ecosystem offers many [inferred] |
| Team fit | Third toolchain next to Go controller; no shared types [inferred] |

### 3.4 Python (kubernetes_asyncio, Authlib, Django/FastAPI)

Not examined in this note (source not read); listed only to mark the gap in coverage.

### 3.5 Side-by-side (informer-related capabilities only; all [read] unless stated)

| Capability | Elixir `k8s` | Go client-go/controller-runtime | Rust kube-rs | Node client-node |
|---|---|---|---|---|
| List+watch with rv tracking | Partial (rv hidden) | Yes | Yes | Yes |
| Relist on 410 with state replace | No (events lost) | Yes | Yes | Yes |
| Bookmarks | Yes (rv only) | Yes | Yes (config) | Not checked |
| Streaming list (`sendInitialEvents`) | No | Yes (WatchListClient) | Yes (opt-in) | Not checked |
| In-memory store + sync gate | No | Yes | Yes (`wait_until_ready`) | Partial (store yes; sync gate not checked) |
| Label selector over cache | No | Yes | Yes (linear) | No (server-side only) |
| Secondary index | No | Yes (`IndexField`) | No | No |
| Backoff on watch error | Fixed 5 s sleeps | Yes (exponential) | Yes (not verified in detail) | Yes (exponential) |
| Shares types with Go controller | No | Yes | No | No |
| Per-request bearer-token client | Yes (cheap `%K8s.Conn{}`, shared pool) | Yes (copy config; share mapper/HTTP client) | Plausible (per-config client) | Yes (per-user `KubeConfig`) |
| SSR (first-party) | Yes (Phoenix) | Yes (stdlib templates / templ) | Not examined | Not examined |
| OIDC lib with nonce+PKCE+state | oidcc_plug yes | zitadel rp yes; go-oidc partly (state/PKCE via x/oauth2) | openidconnect yes (nonce, PKCE) | openid-client yes |
| OIDC session store | custom / Plug.Session | custom | custom | custom |

## 4. Open items (not verified)

- Nothing executed against k3d/Keycloak; per-user client cost in Go/Rust/Node and Elixir not benchmarked.
- Go `Status().Patch`, `StatusError` field access, session library choices, htmx behaviour: not read in source.
- Rust/Node/Python SSR and templating choices: not examined.
- Whether an API server with `impersonate` userInfo is seen by the admission webhook as the impersonated user: not verified.
- Keycloak configuration for `groups` in the ID token, audience, and RS256: Keycloak docs not read.
- Rancher proxy path/auth behaviour for any client: not examined.

## Sources

- Kubernetes docs (`kubernetes/website`, `content/en/docs/reference/`): `access-authn-authz/authentication.md`, `access-authn-authz/user-impersonation.md`, `using-api/api-concepts.md`.
- `kubernetes/client-go`: `rest/config.go`, `tools/cache/{reflector,store,controller,shared_informer,thread_safe_store}.go`, `features/known_features.go`.
- `kubernetes-sigs/controller-runtime`: `pkg/cache/cache.go`, `pkg/cache/internal/cache_reader.go`, `pkg/client/client.go`, `pkg/cluster/cluster.go`.
- `coreos/go-oidc`: `oidc/{oidc,verify,jwks}.go`. `zitadel/oidc`: `pkg/client/rp/relying_party.go`, `pkg/oidc/token.go`, `README.md`. `a-h/templ`: `README.md`, `docs/docs/09-developer-tools/`.
- `kube-rs/kube`: `kube-runtime/src/{watcher.rs,reflector/store.rs}`, `kube-client/src/config/{mod.rs,file_config.rs}`. `ramosbugs/openidconnect-rs`: `src/{lib,claims}.rs`.
- `kubernetes-client/javascript`: `src/{cache,informer,config,oidc_auth}.ts`. `panva/openid-client`: `src/index.ts`.
- `coryodaniel/k8s`: `lib/k8s/client/runner/stream/{watch,list_request}.ex`, `lib/k8s/client/runner/base.ex`, `lib/k8s/client/mint/{connection_registry,http_adapter}.ex`, `lib/k8s/client/api_error.ex`, `lib/k8s/discovery.ex`, `lib/k8s/discovery/{driver/http.ex,driver/file.ex,resource_finder.ex}`, `lib/k8s/conn.ex`, `lib/k8s/conn/auth/token.ex`, `guides/connections.md`. `mruoss/kubereq`: `mix.exs`.
- `wojtekmach/req`: `lib/req.ex`, `mix.exs`. `elixir-grpc/grpc`: `grpc/README.md`, `grpc/mix.exs`.
- `k3d-io/k3d`: `docs/faq/faq.md`, `docs/usage/importing_images.md`, `docs/usage/k3s.md`.
- Project design: `design/resource_portal_c4_container.adoc`, `design/resource_portal_c4_component.adoc` (Web Application, Admission Webhook sections).
