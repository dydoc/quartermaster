# Code walkthrough

A guided tour of the Portal code for readers new to Elixir, in the order a request
flows, with each Elixir idea explained where it first appears. Read it next to the
code. For the overview (modules, sign-in flow, gateway contract) see
[ARCHITECTURE.md](ARCHITECTURE.md).

To try things, run `MIX_ENV=test iex -S mix` in this directory. The test
environment does not start the Keycloak worker or the gateway stream, so it needs
no other services.

**The shape of it.** A request enters Phoenix, passes through a pipeline of small
functions (plugs) that build up a `conn` value, and ends in a controller that
returns a response. State that must outlive a request lives in a long-running
process (`SessionStore`). Everything starts under one supervisor.

## Concepts at a glance

| Concept | In one line | Where to see it |
|---|---|---|
| Process, supervisor | Isolated unit of work; a supervisor restarts crashed children | `application.ex` |
| GenServer | A process with state and callbacks | `SessionStore`, `EventStream` |
| ETS | In-memory table shared between processes | `SessionStore` |
| Pattern matching | Destructure a value and test its shape in one step | `SessionStore.get/1`, `Auth.finish_login/3` |
| Function clauses, guards | Several definitions of one function; the first match wins | `SessionStore.get/1`, `Gateway.handle/1` |
| Pipe `\|>` | Pass the left value as the first argument of the right call | `SessionStore.put/2`, controllers |
| Tagged tuples | `{:ok, value}` / `{:error, reason}` instead of exceptions | everywhere |
| `with` | Chain steps that may fail; stop at the first non-match | `Auth.finish_login/3`, `EventStream.poll/0` |
| Plug, `conn` | Immutable request/response value passed through functions | `router.ex`, `plugs/` |
| Message passing | Processes talk with `send` and receive in `handle_info` | `EventStream` |
| Task | A short-lived process for one job | `EventStream` |
| Comprehension | Loop that can filter by pattern | `SSE.parse/1` |

## Coming from Go

| Go | Elixir in this app |
|---|---|
| goroutine | process |
| channel | a process's mailbox: `send/2`, and `handle_info` receives |
| `value, err` return | `{:ok, value}` / `{:error, reason}` |
| interface | behaviour (`GenServer`, `Plug`), marked with `@impl true` |
| `go func()` / `errgroup` | `Task` |
| mutex-guarded map | ETS table |
| no equivalent | supervisors restart crashed processes |

## Reading an Elixir file

- `use X`, `import X`, `alias X`, `require X` pull in another module. `use
  GenServer` adds the GenServer callbacks and a child spec to the module;
  `import Plug.Conn` lets you call `get_session/2` without the prefix; `alias
  Portal.Gateway` lets you write `Gateway`.
- `def` is public, `defp` is private to the module.
- `@moduledoc`, `@doc` and `@spec` are documentation and a type signature.
  `@impl true` marks a function as implementing a behaviour's callback.
- `&poll/0` is a reference to the function `poll` with one arity (zero arguments);
  `&broadcast/1` is the same for a one-argument function.
- `%{state | mode: :sse}` is "this map with `mode` replaced". The key must
  already exist. Data is never changed in place: you build a new value.
- **Keyword lists** (`[port: 8000]`) are used for options and config, so you see
  `Keyword.merge` there. **Maps** (`%{id: 1}`) hold data, so you see `Map.put`.

## Expected failures vs crashes

Elixir uses two mechanisms, and this app uses both:

- **Expected failures return tagged tuples.** A wrong password, an expired token
  or a 404 is normal, so functions return `{:error, :unauthorized}` and the
  caller matches on it.
- **Unexpected failures crash the process** and a supervisor restarts it ("let it
  crash"). There is no defensive code for things that should not happen.

Two consequences to know here. `EventStream` starts its SSE reader with
`Task.start_link`, and the poll with `Task.async`: both are **linked** to
`EventStream`, so if either crashes, `EventStream` crashes too and its supervisor
restarts it. `poll/0` rescues errors for exactly that reason, so a failed poll only
logs a warning. And `Auth.logout_url/1` catches an `:exit` from `oidcc` so a
missing provider degrades to a local logout instead of crashing the request.

## Startup: `lib/portal/application.ex`

- Elixir code runs in lightweight **processes** that share nothing and talk by
  sending messages. A **supervisor** starts a list of children and restarts one
  if it crashes. `strategy: :one_for_one` restarts only the child that failed.
  The list order is the start order, so the endpoint, which needs the others, is
  last.
- `Portal.Auth.children/0` and `Portal.Gateway.children/0` return lists that are
  empty in tests (no Keycloak or gateway needed). `++` concatenates lists.
- `Phoenix.PubSub` is a message bus inside the app: any process can subscribe to
  a topic and any other can broadcast to it.

Try it: `Supervisor.which_children(Portal.Supervisor)`.

## Server-side sessions: `lib/portal/session_store.ex`

The core idea: the cookie holds a random id, the data lives here.

- `use GenServer` adds the callbacks, and `start_link` is what starts the
  process. It gets a global name (`__MODULE__`), so any code can call
  `Portal.SessionStore.get/1` without a process id.
- **ETS** is an in-memory table created in `init/1` as `:named_table, :public`.
  Public means any process can read and write it directly, so web requests never
  queue behind the GenServer.
- `put/2` builds an unguessable id with `:crypto.strong_rand_bytes(32) |>
  Base.url_encode64(...)`. The **pipe `|>`** passes the left value as the first
  argument of the right function. It inserts a tuple `{id, data, expires_at}`.
- `get/1` is **pattern matching** and **function clauses with guards**:

  ```elixir
  def get(id) when is_binary(id) do
    case :ets.lookup(@table, id) do
      [{^id, data, expires_at}] -> ...   # one row, and its id is the one we asked for
      [] -> :error                       # nothing stored
    end
  end

  def get(_), do: :error                 # anything else, such as nil
  ```

  `^id` pins the variable: it must equal the existing `id`, not rebind it. Elixir
  tries clauses top to bottom. Expired rows are deleted when read.
- `handle_info(:sweep, ...)` is a callback for plain messages. The process
  messages itself every minute (`Process.send_after(self(), :sweep, ...)`) and
  deletes expired rows with an ETS match spec.
- Results are **tagged tuples**: `{:ok, data}` or `:error`.

Try it: `id = Portal.SessionStore.put(%{username: "x"}, 60)`, then
`Portal.SessionStore.get(id)` and `Portal.SessionStore.get("nope")`.

## The login logic: `lib/portal/auth.ex`

A plain module of functions with no process of its own.

- `start_login/0` generates `state` (protects the login against CSRF), `nonce`
  (binds the ID token to this login) and a PKCE `verifier` (proves the party
  exchanging the code is the one that started the login). It asks `oidcc` for the
  Keycloak URL and returns `{:ok, url, %{state:, nonce:, verifier:}}`. The
  controller keeps that map in the encrypted session cookie.
- `finish_login/3` receives the callback's `code` and `state` plus the saved map.
  The function head **destructures the map**, so if nothing was saved the second
  clause answers `{:error, :no_pending_login}`. `Plug.Crypto.secure_compare`
  checks the state in constant time.
- **`with`** runs the happy path and stops at the first step that doesn't match:

  ```elixir
  with {:ok, token} <-
         Oidcc.retrieve_token(code, @provider, config(:client_id), :unauthenticated, opts) do
    {:ok, session_data(token), ttl(token)}
  end
  ```

  If `retrieve_token` returns `{:error, ...}`, `with` returns it unchanged, so the
  error passes straight out. `oidcc` validates the token's signature, `iss`, `aud`,
  `exp` and `nonce`.
- `user_from_claims/2` builds the session map. `claims["preferred_username"] ||
  claims["sub"]` falls back to the id when the name claim is missing.
  `List.wrap` turns a missing or single group into a list.
- `logout_url/1` wraps the `oidcc` call in `catch :exit, _`, as described above.
- `config/2` reads `Application.get_env(:portal, Portal.Auth)`, a keyword list
  set in `config/runtime.exs`.

Try it: `Portal.Auth.user_from_claims(%{"sub" => "1", "preferred_username" =>
"bob", "groups" => ["approvers-a"]}, "tok")`, then without `preferred_username`.

## The request path: router, pipelines, plugs

**The `conn`** is an immutable struct describing the request and response. Every
plug is a function `conn -> conn`; "changing" something means returning a new
struct. That is why code reads `conn |> put_session(...) |> redirect(...)`.

In `router.ex`:

- A `pipeline` is an ordered list of plugs run before a route. `:browser` parses
  the session cookie, checks the CSRF token, sets security headers, then runs
  `FetchUser`.
- `:browser_logout` is the same with `StashSessionId` first and
  `protect_from_forgery, with: :clear_session`. Normally a bad CSRF token raises
  a 403; here it clears the session instead. `StashSessionId` runs *before* the
  check so the session id is not lost (it stores it in `conn.private`).
- `scope ... pipe_through ...` attaches routes to a pipeline. Logout has its own
  scope.

A **module plug** has `init/1` (options, at compile time) and `call/2`:

- `FetchUser` reads the session id from the cookie, looks it up, and does
  `assign(conn, :current_user, user)`, which makes it available as
  `@current_user` in templates. Elixir has no mutation, so it rebinds `conn` to
  keep an intermediate result.
- `RequireUser` has two `call` clauses. The first matches only when
  `assigns.current_user` is a map. Otherwise the second redirects and calls
  `halt()`, which stops the rest of the pipeline.

Try it: `mix phx.routes` (from a shell, not `iex`).

## The controller: `auth_controller.ex`

Each public function is an *action*, `(conn, params) -> conn`.

- `login`: `case` on `start_login()`. On success it stores the three secrets with
  `put_session(:pending_login, ...)` and redirects the browser to Keycloak
  (`redirect(external: url)`). On error it logs, flashes a message and goes home.
- `callback` has **two clauses**. The first matches only when the params contain
  both `"code"` and `"state"`; anything else falls to the second. On success it
  calls `SessionStore.put(user, ttl)`, then `configure_session(renew: true)`
  regenerates the cookie (against session fixation), deletes the pending secrets
  and saves `session_id`. It logs only the error reason, never tokens.
- `logout` takes the session id from `conn.private` (set by `StashSessionId`),
  reads the user *first* because the ID token is needed for the Keycloak
  redirect, deletes the entry, drops the cookie, and redirects to Keycloak when a
  logout URL exists.
- `~p"/"` is a verified route: the compiler warns if the path does not exist, and
  `mix precommit` turns warnings into errors.

## The gateway client: `lib/portal/gateway.ex`

- A thin wrapper over `Req`. `new_request/1` builds the base request: base URL,
  bearer token from config, no retries, a 10 second timeout. `Keyword.merge` lets
  tests inject a fake transport and callers add options.
- `get/1` and `post/3` add the user's token in the `x-user-token` header for
  writes only.
- `handle/1` is a table of pattern-matching clauses that turn an HTTP response
  into `{:ok, body}` or a specific `{:error, ...}`. **Order matters**:

  ```elixir
  defp handle({:ok, %Req.Response{status: 401, body: %{"error" => "user_token"}}}),
    do: {:error, :unauthorized}

  defp handle({:ok, %Req.Response{status: 401}}), do: {:error, :gateway_unauthorized}
  ```

  The specific 401 must come first. That is how "the user's token expired" is
  told apart from "our shared token is wrong". `when status in 200..299` is a
  guard on a range.

## Live updates: `event_stream.ex` and `sse.ex`

`EventStream` is a GenServer whose state is a map: `mode`, `task`, `poll_timer`
and `poll_task`.

- `init` returns `{:ok, state, {:continue, :connect}}`, which schedules
  `handle_continue` right after startup, so connecting does not block the
  supervisor.
- `start_sse` starts a `Task` (a short-lived process) that runs `stream/2` and
  then sends `{:sse_ended, ref, reason}` back. `make_ref()` creates a unique
  reference so stale messages from earlier attempts can be ignored.
- `stream/2` uses `Req.get(into: fun)`, which calls the function for each chunk of
  the response. It parses the chunk with `SSE.parse`, broadcasts the complete
  events, and keeps the unfinished tail in `resp.private` to prepend to the next
  chunk. `{:cont, ...}` keeps reading and `{:halt, ...}` stops.
- `SSE.parse(buffer, chunk)` is a pure function. It splits on blank lines
  (`"\n\n"`); `Enum.split(parts, -1)` separates the last piece, which may be
  incomplete, from the complete ones. `for {"data", v} <- fields, do: v` is a
  **comprehension** that also filters by pattern, keeping only the `data` lines.
- The `handle_info` clauses are a small state machine, matched top to bottom:

  ```elixir
  def handle_info({:sse_ready, ref}, %{task: {_, ref}} = state), do: ...
  def handle_info({:sse_ended, ref, reason}, %{task: {_, ref}} = state), do: ...
  def handle_info(:poll, %{mode: :polling} = state), do: ...
  def handle_info(:retry_sse, %{mode: :polling} = state), do: ...
  def handle_info(_other, state), do: {:noreply, state}   # catch-all
  ```

  Note `ref` appears twice in the first two heads: the message's ref and the one
  in the state must be **equal** for the clause to match. A message from an older
  SSE attempt has a different ref, so it falls through to the catch-all and is
  ignored. `:poll` only matches while `mode: :polling`, so a timer that fires after
  SSE took over does nothing.
- `fall_back` schedules an SSE retry and starts polling. `start_poll` runs
  `poll/0` in `Task.async`, and only when none is in flight (it matches
  `poll_task: nil` in the function head). `schedule_poll` always cancels the
  previous timer first, so there is exactly one poll loop. `poll/0` uses
  `with ... else` and `rescue` so a failed poll only logs a warning.
- Events go out with `Phoenix.PubSub.broadcast` on the topic `"gateway:events"`.

Try it: `Portal.Gateway.SSE.parse("", "event: a\ndata: {}\n\n")`, then feed it a
partial chunk and pass the returned remainder back in with the rest.

## Config: `config/runtime.exs`

Read at boot. `env_or_dev_default` is an anonymous function: in prod it calls
`System.fetch_env!`, which crashes the boot if the variable is missing; elsewhere
it falls back to the dev default. A dev URL or token therefore cannot reach
production silently.

## How the tests mirror this

- `session_store_test`, `sse_test`, `auth_test`: pure functions, fast.
- `gateway_test`: `Req.Test.stub` replaces the HTTP transport per test.
- `event_stream_test` checks the timer logic with stubs; `event_stream_sse_test`
  runs a real local server.
- `auth_controller_test` and `require_user_test` use `Phoenix.ConnTest`.
