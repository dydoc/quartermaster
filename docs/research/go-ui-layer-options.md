# Go UI layer options for the all-in-one Web App (round 3 of quartermaster-14e.1)

Date: 2026-12-02. Facts only, no recommendation. Primary sources only (project READMEs, repo docs, official doc sites, GitHub API metadata). Tags: **[read]** = read in the cited source; **[inferred]** = my reasoning, not stated by a source. Nothing was built or run; no option was tried against k3d/Keycloak.

## 1. Scope and requirements

Assumes round 2 section 3.1 (Go all-in-one: controller-runtime cache + OIDC lib + session code we write; `docs/research/web-app-stack-options.md`). Question: alternatives to "templ / html/template + htmx" for the UI layer. What the UI must do (`design/resource_portal_c4_component.adoc`, Web Application section) [read]:

| # | Requirement | Source in design doc |
|---|---|---|
| U1 | Catalogue page: list `ResourceCatalogue` entries and their parameter schemas | Catalogue Handler |
| U2 | Submit form for a resource type, generated from the entry's `parameterSchema` (JSON Schema/OpenAPI); params validated against the schema in the Submission Handler; CEL cross-field rules enforced server-side | Submission Handler; user brief |
| U3 | Cluster selection UI when `clusterSelector` matches several clusters | Submission Handler |
| U4 | Approval queue with approve/reject and a diff view (update actions carry `previousParameters`) | Approver Handler; user brief |
| U5 | Status and history pages with live phase updates, fed by the in-process informer cache | Status Handler, Informer Cache |
| U6 | Session cookie from OIDC auth-code flow; every request authenticated by the Go process | OIDC Session Manager, HTTP Handler |

Constraint: 2-day hackathon; FE person knows Elixir/Phoenix (LiveView), not necessarily Go or JS tooling; backend in Go.

Note on htmx versions: GitHub releases show htmx v4.0.2 (2026-11-18, latest) and v2.0.11 (2026-11-01) as parallel lines; the docs in the repo's default branch still describe 2.x (SSE and WebSocket as extensions `htmx-ext-sse`, `htmx-ext-ws`). I did not read 4.x docs; version-specific htmx statements below refer to the 2.x docs [read: `www/content/docs.md`, `extensions/sse.md`; `gh api repos/bigskysoftware/htmx/releases`].

## 2. Options at a glance

Metadata from the GitHub API on 2026-12-02 (stars, last push, latest release) [read].

| Option | Layer | Stars | Last push | Latest release |
|---|---|---|---|---|
| templ | Go HTML components (codegen) | 10.6k | 2026-12-01 | v0.3.1118 (2026-11-12) |
| html/template (stdlib) | Go templates | n/a | n/a | part of Go |
| gomponents | Go HTML components (pure Go) | 1.9k | 2026-10-06 | v1.4.0 (2026-10-06) |
| htmx (baseline) | client JS, HTML-over-the-wire | 49.7k | 2026-11-20 | v4.0.2 (2026-11-18); v2.0.11 |
| Alpine.js | client JS, local state | 32.1k | 2026-12-01 | v3.17.6 (2026-12-01) |
| Datastar + `datastar-go` | client JS + Go SDK, SSE-first | 5.3k / 213 | 2026-11-19 / 2026-06-02 | v1.0.5 (2026-11-09) / tag v1.2.2 |
| Unpoly | client JS, fragment updates | 2.8k | 2026-11-23 | tag v3.15.0 |
| Hotwire Turbo (+ Stimulus) | client JS, Streams | 7.4k / 13.1k | 2026-11-18 / 2026-12-01 | Turbo v8.0.23 (2026-01-29); Stimulus v3.2.2 (2023-08-07) |
| go-via/via | Go "live" framework (SSE) | 40 | 2026-11-29 | v0.10.0 (2026-10-24), pre-1.0 |
| livetemplate | Go "live" framework (HTTP/WS) | 12 | 2026-12-02 | v0.27.2 (2026-12-02), alpha |
| jfyne/live | Go LiveView-style (WS) | 748 | 2026-04-13 | v0.16.3 (2026-02-03) |
| go-live-view | Go backend for Phoenix LiveView JS client | 9 | 2025-07-01 | v0.1.0 (2025-07-01), WIP |
| livefir/fir | Go reactive HTML | 180 | 2025-10-19 | v0.6.5 (2025-04-06) |
| go-app | Go to WASM PWA (client-side) | 9.0k | 2026-11-03 | v11.1.5 (2026-11-03) |
| React + rjsf | JSON API + SPA | 253k (react) / 16.0k | 2026-12-02 | rjsf v6.11.1 (2026-11-05) |
| React/Vue/Angular + JSON Forms | JSON API + SPA | 2.8k | 2026-11-30 | v3.8.0 (2026-06-16) |
| Svelte + svelte-jsonschema-form | JSON API + SPA | 171 (lib); 90.1k (svelte) | 2026-12-01 | `@sjsf/*` 3.10.0 (2026-11-14) |

Not examined: Go-based `html/template` alternatives (pongo2, jet, gonja beyond one metadata lookup), Rust/other server stacks, Phoenix itself.

## 3. Server-rendered Go options

### 3.1 Baseline for comparison: templ + htmx (round 2 assumption)

| Aspect | Facts |
|---|---|
| Rendering | templ components are compiled to Go by `templ generate` (extra build step); handlers use `templ.Handler(component)`. By default the whole template is rendered to a buffer, then sent; opt-in streaming with `templ.WithStreaming()` and `templ.Flush()` [read: templ docs `05-server-side-rendering/05-streaming.md`] |
| Dev loop | `templ generate --watch --proxy="http://localhost:8080" --cmd="go run ."`; proxy on `localhost:7331` injects a reload script and uses SSE `/_templ/reload/events`; HTML/text-only edits don't need a server restart under `TEMPL_DEV_MODE`; alternatives `air`, `wgo` [read: `09-developer-tools/03-live-reload.md`]. Proxy requires a `<body>` tag and `text/html` content type [read] |
| Components/layout | `{ children... }` for composition, `templ.WithChildren` from Go [read: `10-template-composition.md`]; `templ.Fragment("name")` renders a subsection of a template, aimed at htmx partials [read: `19-fragments.md`] |
| Form from JSON Schema | No built-in. Components are Go functions, so a recursive "schema node -> component" function is possible [inferred] |
| Live updates | htmx: SSE and WebSocket via extensions (`sse-connect`, `sse-swap`, `hx-trigger="sse:<name>"`) [read: htmx 2.x docs]. SSE is one-way; extension connects an `EventSource` from HTML [read] |
| Styling | Any CSS. templ docs list `shadcn-templ` (1:1 shadcn/ui port, "no npm, no Node", 50+ components, CLI copies source into the project; 1.8k stars, pushed 2026-12-02) [read: `15-component-libraries/index.md`; GitHub API] |
| Phoenix fit | HEEx-like in spirit: components + attributes + slots (`children`). No server-held process state; each interaction is a stateless HTTP request [inferred] |
| Maturity | templ 10.6k stars, active daily; htmx 49.7k stars, 4.0 GA since 2026-08-28 [read] |

### 3.2 html/template (stdlib) as the renderer, with any of the client libs below

- Rendering: standard `html/template`, no build step; compiled into the binary or read from disk [inferred; stdlib].
- Dev loop: no hot reload built in; restart on change, or use `air`/`wgo` (both named in the templ docs for Go reload) [read: `03-live-reload.md`]. Template files parsed from disk each request gives edit-refresh without restart [inferred].
- Layout/components: `define`/`template`/`block` actions; passing multiple values to sub-templates needs helper funcs or a dict-style func [inferred]. gomponents' author states the data-passing difficulty as his reason for writing it [read: gomponents README FAQ].
- Form from JSON Schema: recursive `{{template "field" .}}` over a `map[string]any` schema is possible [inferred]; no off-the-shelf Go library found (see section 6).
- Phoenix fit: closest to EEx without function components; weaker than HEEx on slots/attrs [inferred].

### 3.3 gomponents

| Aspect | Facts |
|---|---|
| Rendering | HTML as pure Go function calls (`Nav(...)`, `A(Href(..), Text(..))`); renders to an `io.Writer`; `If`, `Iff`, `Map`, `Group`, `Text`, `Raw` helpers; no external dependencies [read: README] |
| Dev loop | No extra build step (README: "pure Go, with no extra build step like Templ, so it works with all tools that already support Go") [read]. Reload = restart Go process (`air`/`wgo`) [inferred] |
| Components/layout | Components are Go functions returning `Node`; `gomponents/components` package has higher-level helpers; `gomponents-starter-kit` application template [read: README] |
| Form from JSON Schema | No built-in. Because markup is ordinary Go, mapping a schema struct to nodes is a normal function with type checking [inferred]; sibling project `gomponents-htmx` (124 stars, v0.6.1, last push 2024-10-11) provides htmx attributes [read: GitHub API] |
| Live updates | Not part of the library; pair with htmx/Datastar/Unpoly [read: README has an `x/` area; no SSE package seen] |
| Styling | Any CSS; no component kit in the README [read] |
| Phoenix fit | Different idiom from HEEx (Go DSL, closer to Elixir `Phoenix.HTML` tag helpers / `Phoenix.Component` function components as plain functions) [inferred]. README also ships a Claude Code/Codex "skill" for the library [read] |
| Maturity | 1.9k stars; README claims "mature and stable, no breaking changes", 100% test coverage; v1.4.0 2026-10-06 [read] |

### 3.4 Datastar (+ templ, gomponents or html/template)

| Aspect | Facts |
|---|---|
| Rendering | HTML-over-the-wire with `data-*` attributes (`data-on:click="@post('/endpoint')"`, `data-bind`, `data-text`). Backend responds with `text/html` (morphed into DOM by element id) or `text/event-stream` with `datastar-patch-elements` / signal-patch events; "multiple events, long-lived connection" [read: data-star.dev guide `getting_started`] |
| Dev loop | One `<script type="module">` tag (12.52 KiB per README; self-host recommended); no npm required [read: Datastar README, guide]. VS Code extension and IntelliJ plugin for `data-*` autocomplete [read: guide]. Server reload as in 3.1/3.3 |
| Go integration | `github.com/starfederation/datastar-go` (needs Go 1.24+): `datastar.ReadSignals`, `datastar.NewSSE(w, r)`, `PatchElements`, `RemoveElement`, `MarshalAndPatchSignals`, `ExecuteScript`, `Redirect` [read: SDK README]. templ docs have a Datastar page and cite the Northstar boilerplate (templ + Datastar) [read: `05-server-side-rendering/04-datastar.md`]. The templ page uses older method names (`MergeFragmentTempl`) than the current SDK README (`PatchElements`), so examples may lag [read; inferred] |
| Components/layout | Whatever server templating you use ("Backend Templating: use your templating language to keep things DRY") [read: Tao of Datastar] |
| Form from JSON Schema | No built-in. Form fields bind to client signals via `data-bind`; `@post(url, {contentType: 'form'})` sends `application/x-www-form-urlencoded`, multipart optional [read: reference/actions]. Server-side validation errors can be returned as patched HTML [inferred] |
| Live updates | First-class: SSE is the default response type; reconnect with `retry` option (`'auto'` default, `retryMaxCount` default 10, max wait 30000 ms); `openWhenHidden` option; recommended CQRS pattern: one long-lived `@get` stream for reads (`data-init="@get('/cqrs_endpoint')"`) plus short `@post`s for writes [read: reference/actions, Tao of Datastar] |
| Styling | Any CSS; no kit in the repo [read] |
| Phoenix fit | Closest "push from server" mental model among HTTP-based options: server owns state and pushes DOM patches over a long-lived connection, similar to LiveView diffs but with morphing HTML instead of a diff protocol, and no server-held per-socket process [inferred]. Per-tab state held in client signals, not on the server [read: Tao: "most state should live in the backend", "use signals sparingly"] |
| Maturity | v1.0.5 (2026-11-09), 5.3k stars. Site nav shows a paid "Datastar Pro" tier; which features are Pro was not examined [read nav]. Tao of Datastar describes itself as "a set of opinions from the core team" [read] |
| Risks noted by sources | `data-*` expressions are evaluated JavaScript; a strict CSP cannot stop an injected expression (go-via docs, which build on Datastar) [read: go-via.dev/why] |

### 3.5 Alpine.js (with htmx, or alone)

- Rendering: client-side, declarative attributes (`x-data`, `x-on`, ...) on server-rendered HTML; one `<script>` from `packages/alpinejs/dist/cdn.js`, no build step needed; plugins in the same repo include `collapse`, `focus`, `history`, `intersect`, `csp` (CSP-safe build) [read: Alpine README]. v3.17.6, 32.1k stars, pushed 2026-12-01 [read].
- Role: local UI state (toggles, modal open, tabs, diff-pane switch), not a data layer. No server push of its own; combine with htmx SSE extension or EventSource [inferred]. htmx docs list an `alpine-morph` extension for swaps [read: htmx docs].
- Dev loop, layout, forms from schema: not provided; inherits from the server renderer [inferred].
- Phoenix fit: analogous to `Phoenix.LiveView.JS` + Alpine used in Phoenix apps for client-only state [inferred].

### 3.6 Unpoly

| Aspect | Facts |
|---|---|
| Rendering | Links, forms, and fragments get `up-*` attributes; server returns HTML (full page is fine) and Unpoly swaps the targeted fragment; `up-layer="new"` opens overlays/modals; "every URL keeps working on its own"; degrades without JS; zero dependencies [read: Unpoly README] |
| Dev loop | Script + CSS include or npm; no build required [read: README] |
| Forms | `[up-validate]`: when a field changes the form is submitted to the server, which re-renders form state from current field values; the form group around the field is updated; "dependent elements" updatable; "Validating while typing" and race-condition handling documented [read: unpoly.com/up-validate]. Fits server-side CEL cross-field rules since validation lives in the Go handler [inferred] |
| Live updates | `[up-poll]` reloads a fragment periodically (default 30 s, `up-interval`); for push, docs show a "few lines" compiler that opens an `EventSource` (or WebSocket) and calls `up.reload()`; `EventSource` reconnects by itself, WebSocket does not; HTTP/1.1 limits open streams per origin to a small number, so serve over HTTP/2 [read: `src/unpoly/pages/real-time-updates.md`]. SSE is therefore hand-written JS, not an attribute |
| Components/layout | Server-side; Unpoly adds layers (overlays), `up-main`, targets [read: README] |
| Styling | Any CSS [read] |
| Phoenix fit | Page-oriented, closer to `live_redirect`/`live_patch` navigation than to LiveView state; no server-held state [inferred]. Docs examples are Rails-flavoured; "works with any language" [read] |
| Maturity | 2.8k stars; tag v3.15.0; pushed 2026-11-23; no GitHub "release" objects (tags only) [read: GitHub API] |

### 3.7 Hotwire (Turbo Drive/Frames/Streams + Stimulus)

- Rendering: Turbo Drive/Frames swap HTML; Turbo Streams are `<turbo-stream>` elements (actions like append/remove) that can arrive over WebSocket, SSE, or as a form-submission response [read: turbo.hotwired.dev/handbook/streams]. The server must emit `text/vnd.turbo-stream.html` (examples are Rails controllers) [read].
- Live updates: `<turbo-stream-source src=...>`; `ws://`/`wss://` makes a WebSocket, otherwise `EventSource`; docs recommend the Mercure protocol (SSE) for non-Rails backends [read: same page].
- Go support: no first-party Go library; Go app hand-writes `<turbo-stream>` markup and the SSE endpoint [inferred; none seen in Turbo docs]. `htmx` repo ships a "migration guide from Hotwire/Turbo" [read: `www/content/migration-guide-hotwire-turbo.md`].
- Dev loop: JS via importmap/bundler; Stimulus controllers for client behaviour need JS authoring [inferred]. Stimulus last release v3.2.2 (2023-08-07), Turbo v8.0.23 (2026-01-29) [read: GitHub API].
- Phoenix fit: Streams resemble LiveView streams/PubSub-driven DOM patching; Turbo is more JS-owned [inferred].

### 3.8 Go "live" frameworks that imitate LiveView

These move state into a server-side session/struct and push diffs, unlike the stateless options above.

| Project | Model | Transport | Maturity |
|---|---|---|---|
| go-via/via | "A page is a struct, a click is a method call"; HTML via Go `h` package (no template language); client script ships inside the module; `via.State`, `via.Signal`, `topic` pub/sub; test package `vt` drives pages without a browser [read: README, go-via.dev/why] | SSE only, one stream per live tab; actions are POSTs; "there is no WebSocket transport"; state lives on the server, one process unless you bridge; proxies must not buffer streams; needs Go 1.27+ [read: README, why] | 40 stars, v0.10.0 (2026-10-24), pre-1.0 "API can change between minor versions" [read] |
| livetemplate/livetemplate | Standard `html/template`-style `.tmpl` files; controller (singleton) + state (cloned per session); button `name` routes to controller method; server diffs template output and sends only changed values; falls back to normal form POST without JS; WebSocket optional for cross-tab fan-out (`ctx.Publish`, `ctx.Subscribe`); `lvt` CLI scaffolds CRUD and dev server; pub/sub; Redis-backed sessions for scaling [read: README] | HTTP; WebSocket optional; TypeScript client `@livetemplate/client` from CDN or vendored npm, pinned per server version [read] | 12 stars, v0.27.2 (2026-12-02), README: "Alpha: API may change before v1.0" [read] |
| jfyne/live | "Inspired by and borrowing from Phoenix LiveViews"; `net/http` compatible; uses Go templates; examples include Alpine.js, chat, todo, clocks, pagination, cluster; live components [read: README] | WebSocket [read: README mentions; details not verified] | 748 stars, v0.16.3 (2026-02-03), last push 2026-04-13 [read] |
| go-live-view/go-live-view | Go backend speaking the actual Phoenix LiveView JS client protocol (`phoenix_live_view` JS from unpkg in the example); events/uploads/hooks follow upstream LiveView docs; `Mount`, `Params`, `Event`, `Render` lifecycle; "dynamic" package for diffs/comprehensions/streams [read: README] | Phoenix channel/WebSocket (JS client) [read] | 9 stars, v0.1.0 (2025-07-01), README: "very much a work in progress, API not stable" [read] |
| livefir/fir | "Build reactive html apps in Go" [read: README listing; contents not examined further] | n/a | 180 stars, v0.6.5 (2025-04-06) [read: GitHub API] |

- Dev loop for all: Go process restart (no codegen for via/livetemplate/live) [inferred]; livetemplate `lvt` has a dev server [read: README mentions "Code generator and dev server"].
- Form from JSON Schema: none of these ships it [inferred; not seen in READMEs]. Live validation hooks exist as normal event handlers (livetemplate: "validation errors flow to templates automatically") [read].
- Live updates: built in; for Quartermaster the informer cache callbacks would call `Publish` (livetemplate) or `topic.Publish` (via) [inferred from the pub/sub APIs shown in READMEs].
- Phoenix fit: highest conceptual match to LiveView of all Go options (server-held state, events as methods, diff push); go-live-view is the only one that reuses the Phoenix JS client, so LiveView docs for events/hooks apply [read]. Differences: no OTP supervision, goroutine/mutex state handling in Go (via README example uses `sync.Mutex`) [read].
- All carry ecosystem risk (small star counts, pre-1.0/alpha); jfyne/live is the largest and has not released since 2026-02 [read].

## 4. Go JSON API + JS SPA (contrast)

Common shape: Go serves JSON (reads from informer cache; writes with the user's token), plus a static bundle. For OIDC the browser holds a session cookie issued by the Go process (cookie-session BFF) or does the code flow itself; round 2 showed Go OIDC libs leave session storage to us [read: round 2 section 3.1; design doc OIDC Session Manager]. Which pattern fits the design's "every request authenticated by the Web App process" is not specified in sources.

### 4.1 Build and dev loop (shared)

- Vite dev server has `server.proxy` to forward `/api` to the Go process; WebSocket proxying supported [read: `docs/config/server-options.md`]. Vite v8.4.1 (2026-12-02), 84.3k stars [read].
- Production bundle: static files; Go can serve them from `embed` (stdlib) [inferred]. SvelteKit docs: SPA mode via `adapter-static` with a fallback page (`fallback: '200.html'`), with a warning of a "large negative performance impact" vs prerendering [read: kit docs `55-single-page-apps.md`].
- Needs Node/pnpm toolchain in the repo; hot module reload via Vite; Go side restart separate [inferred]. JSON Forms' own repo requires Node v24+ and pnpm 11+ for development of the library (not for consuming it) [read].

### 4.2 React + react-jsonschema-form (rjsf)

| Aspect | Facts |
|---|---|
| Form from schema | "A simple React component capable of using JSON Schema to declaratively build and customize web forms" [read: README]. Themes: Ant Design v6, Chakra UI v3, Daisy UI v5, Fluent UI v9, Mantine v9, Material UI v9, React-Bootstrap (Bootstrap 5), shadcn, Bootstrap 3 (deprecated) [read]. Validators: `@rjsf/validator-ajv8`, `validator-ata`, `validator-cfworker` [read: `packages/` listing, README] |
| Cross-field / server errors | `customValidate` prop for client rules; `extraErrors` prop injects externally-supplied errors "can be used to implement asynchronous validation", blocking submit by default; `extraErrorsAreWarnings`; `liveValidate: 'onChange'/'onBlur'`, `liveErrors` [read: `packages/docs/docs/api-reference/form-props.md`]. Server-side CEL errors can be mapped into `extraErrors` [inferred; format mapping not verified] |
| UI customisation | `uiSchema`, custom widgets/fields/templates [read: docs site named in README; specifics not opened] |
| Live updates | Browser `EventSource`/WebSocket in app code (no library requirement) [inferred] |
| Components/layout | Whatever React ecosystem you add (router, UI kit) [inferred] |
| Phoenix fit | Largest conceptual distance from LiveView; client owns state. React ecosystem decisions (router, data fetching, state) are the dev's [inferred] |
| Maturity | rjsf 16.0k stars, v6.11.1 (2026-11-05), pushed 2026-12-02; React 19.3.1 (2026-10-14) [read] |

### 4.3 JSON Forms (EclipseSource)

- Renderer sets for React (`packages/react`, `material-renderers`, `vanilla-renderers`), Angular (`angular`, `angular-material`), Vue (`vue`, `vue-vanilla`, `vue-vuetify`) [read: `packages/` listing]. The Vue package is at 3.9.0-alpha.4 on the default branch with Vue ^3.5 peer [read: `packages/vue/package.json`].
- Model: JSON Schema (data) plus separate UI Schema (layout) [read: jsonforms.io referenced in README; UI-schema concept from docs, not opened here].
- Errors: React `JsonForms` component accepts `ajv`, `validationMode`, and `additionalErrors?: ErrorObject[]` props [read: `packages/react/src/JsonForms.tsx`], so server-side errors in Ajv error shape can be injected [inferred].
- Maturity: 2.8k stars, v3.8.0 (2026-06-16), pushed 2026-11-30; EclipseSource offers commercial support [read: README].
- Phoenix fit: framework-agnostic across React/Vue/Angular; the Vue option gives a non-React path [inferred].

### 4.4 Svelte and Vue forms from JSON Schema

- Svelte 5: `svelte-jsonschema-form` (`@sjsf/*`), "unofficial port of react-jsonschema-form"; themes: basic (plus Pico CSS), daisyUI v5, Flowbite Svelte, Skeleton v5, shadcn-svelte, others experimental; validators: Ajv v8 (incl. precompiled), Zod v4, Valibot, `@cfworker/json-schema`, schemasafe, Standard Schema; install via `npx sv add @sjsf` [read: README]. 171 stars, release `@sjsf/*` 3.10.0 (2026-11-14) [read: GitHub API]. Svelte 5.59.2 (2026-11-25), 90.1k stars; SvelteKit adapter-static for SPA output [read].
- Vue: JSON Forms `vue`, `vue-vanilla`, `vue-vuetify` (4.3); `koumoul-dev/vuetify-jsonschema-form` 579 stars, latest release v3.0.0 (2024-11-14), pushed 2026-11-30 [read: GitHub API]. Vue core 3.5.46 (2026-11-20) [read].
- Phoenix fit: Svelte/Vue templates are closer to HEEx syntax than JSX [inferred; subjective].

### 4.5 Go to WebAssembly SPA

- `go-app`: "progressive web apps with Go and WebAssembly", declarative syntax, components in Go, served with `net/http`; SEO-friendly and offline-capable per README; requires Go 1.26+; 9.0k stars, v11.1.5 (2026-11-03) [read: README, GitHub API]. A client-side Go UI with no JS framework; JSON Schema form support not provided [inferred]. Also `vugu` (5.0k stars, last push 2026-09-23, no GitHub releases) [read: GitHub API; not otherwise examined].

## 5. Cross-cutting comparison

Rows marked "n/p" = not provided by the project itself.

| Option | Build step | Hot reload | Schema-form built in | Server push | State location | Phoenix likeness (inferred) |
|---|---|---|---|---|---|---|
| templ + htmx | `templ generate` | proxy reload, restart on Go change | no | SSE/WS extensions | stateless server, htmx on client | low-medium (components yes, stateful no) |
| html/template + htmx | none | restart / `air` | no | SSE/WS extensions | stateless | low |
| gomponents + htmx | none | restart / `air` | no | via htmx ext | stateless | low-medium |
| templ/gomponents + Datastar | templ: yes; gomponents: none | as left | no | SSE native | server truth, client signals | medium (push model) |
| + Alpine | none | n/a | no | n/p | client-local | n/a (companion) |
| + Unpoly | none | n/a | no (but `up-validate` round trips) | polling; SSE hand-coded | stateless | low-medium |
| + Turbo/Stimulus | none (JS bundling optional) | n/a | no | WS/SSE Streams, hand-emitted markup | stateless | medium |
| go-via | none | restart | no | SSE | server per tab | high (concept), small/pre-1.0 |
| livetemplate | none | `lvt` dev server | no | HTTP + optional WS | server per session | high (concept), alpha |
| jfyne/live | none | restart | no | WS | server per socket | high (concept), older |
| go-live-view | none | restart | no | WS (Phoenix JS client) | server per socket | highest (same client) , WIP v0.1.0 |
| React + rjsf | Node/Vite | Vite HMR | yes | app JS (`EventSource`/WS) | client | low |
| Vue/Angular/React + JSON Forms | Node/Vite | Vite HMR | yes | app JS | client | low |
| Svelte + sjsf | Node/Vite/SvelteKit | Vite HMR | yes (community port of rjsf) | app JS | client | low-medium |
| go-app (WASM) | `GOARCH=wasm` build | n/p | no | app Go | client | low |

### 5.1 Requirement coverage notes

- U2 (schema form): only the SPA libraries (rjsf, JSON Forms, sjsf, vuetify-jsonschema-form) ship a schema-to-form renderer. For every server-rendered option the form generator is hand-written Go (schema node -> input by `type`/`enum`/`format`/`required`/`min`/`max`) [inferred]. A GitHub repository search for Go libraries rendering JSON Schema to HTML forms returned only abandoned or unrelated projects (e.g. `goschemaform`, AngularJS output, last push 2016) [read: GitHub search results, 2026-12-02]. CEL cross-field rules live server-side in all options by design; Go-side JSON Schema validators exist (`santhosh-tekuri/jsonschema`, 1.3k stars, v6.0.3 2026-08-06) [read: GitHub API; capabilities not opened].
- U4 (diff view): none of the options reviewed provides a diff component; textual diff is Go code (render `previousParameters` vs `parameters`) on the server-rendered side, or a JS diff lib on the SPA side [inferred; no source reviewed].
- U5 (live status): SSE push is native in Datastar, via, livetemplate/live (WS); htmx and Turbo via extension/attribute; Unpoly via polling attribute or a short compiler; SPA via browser `EventSource`/WebSocket. The Go side of SSE is stdlib `http.Flusher` or a library (e.g. `tmaxmax/go-sse`, 533 stars, last push 2026-11-06) [inferred; GitHub API for stars]. Server filter per user (design: filter by `spec.requester`) is app code in all options.
- U6 (session): no UI option changes the round 2 conclusion that session handling is our code [read: round 2]. SPA options add CORS/cookie decisions (`SameSite`, same origin when Go serves the bundle) [inferred].

### 5.2 Styling options (Go-friendly)

| Option | Facts |
|---|---|
| Tailwind CSS | v4.3.5 (2026-11-06), 99k stars; release assets include standalone binaries `tailwindcss-macos-arm64`, `tailwindcss-macos-x64`, `tailwindcss-linux-x64` (no Node needed) [read: GitHub releases] |
| daisyUI | v5.8.3 (2026-11-26), 43k stars; release assets are `daisyui.js`/`daisyui.mjs` (a Tailwind plugin shape) [read: GitHub releases]; usable without Node via the standalone Tailwind binary is plausible but not verified [inferred] |
| Pico CSS | repo is archived on GitHub (last release v2.1.1, 2025-03-15) [read: GitHub API]; still listed as a theme by sjsf [read] |
| shadcn-templ | templ components, vanilla JS, no npm/Node [read: templ docs] |
| UI kits for SPA | rjsf themes listed in 4.2; sjsf themes in 4.4 [read] |

## 6. Open items (not verified)

- Nothing built or run; no timings for "time to first working form" per option. Hackathon cost estimates not attempted.
- htmx 4.x documentation not read; 2.x behaviours may differ.
- Datastar "Pro" feature boundary, `data-*` CSP implications beyond the go-via note, and morph behaviour with form inputs not examined.
- go-via, livetemplate, jfyne/live, go-live-view, fir: only READMEs and one docs page (via "why") read; no source/code-level checks of transport details, scaling, or reconnection (jfyne/live WebSocket claim is from README keywords only).
- Turbo/Stimulus Go server patterns: no first-party material found.
- rjsf `uiSchema` details, JSON Forms UI-schema model, and whether CEL error output maps cleanly to Ajv-shaped errors: not examined.
- Whether Go `html/template` partial/fragment ergonomics need a helper library: not examined; no source read for pongo2/jet/gonja.
- Diff-view components (Go or JS) not researched.
- OIDC + SPA pattern (BFF vs token in browser) not researched beyond round 2.

## Sources

- templ docs: `a-h/templ` `docs/docs/` pages `09-developer-tools/01-cli.md`, `03-live-reload.md`, `05-server-side-rendering/03-htmx.md`, `04-datastar.md`, `05-streaming.md`, `03-syntax-and-usage/10-template-composition.md`, `19-fragments.md`, `15-component-libraries/index.md`; `README.md`.
- gomponents: `maragudk/gomponents` README (FAQ); `maragudk/gomponents-htmx` metadata.
- htmx: `bigskysoftware/htmx` README, `CHANGELOG.md`, `www/content/docs.md`, `www/content/extensions/sse.md`, releases API.
- Datastar: `starfederation/datastar` README; `starfederation/datastar-go` README; https://data-star.dev/guide/getting_started, `/guide/the_tao_of_datastar`, `/reference/actions`.
- Alpine: `alpinejs/alpine` README. Unpoly: `unpoly/unpoly` README, `src/unpoly/pages/real-time-updates.md`, https://unpoly.com/up-poll, `/up-validate`. Turbo: https://turbo.hotwired.dev/handbook/streams.
- Go live frameworks: `go-via/via` README and https://go-via.dev/why; `livetemplate/livetemplate` README; `jfyne/live` README; `go-live-view/go-live-view` README; `livefir/fir` metadata.
- SPA: `rjsf-team/react-jsonschema-form` README, `packages/docs/docs/api-reference/form-props.md`, `packages/` listing; `eclipsesource/jsonforms` README, `packages/` listing, `packages/react/src/JsonForms.tsx`, `packages/vue/package.json`; `x0k/svelte-jsonschema-form` README; `sveltejs/kit` `documentation/docs/25-build-and-deploy/55-single-page-apps.md`; `vitejs/vite` `docs/config/server-options.md`; `maxence-charriere/go-app` README.
- Styling: `tailwindlabs/tailwindcss`, `saadeghi/daisyui`, `picocss/pico` GitHub release/repo API.
- Repo metadata (stars, last push, latest release, archived flag): GitHub REST API, queried 2026-12-02.
- Internal: `docs/research/web-app-stack-options.md` (round 2, section 3.1), `design/resource_portal_c4_component.adoc` (Web Application section).
