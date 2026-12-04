defmodule Portal.Gateway do
  @moduledoc """
  HTTP client for the K8s Gateway (see ADR 0001).

  The gateway returns raw Kubernetes object JSON, so the shapes are the CRD
  shapes. Reads authenticate with the shared static bearer token only. Writes
  also forward the logged-in user's token in `X-User-Token`, and the gateway
  uses *only* that token against the Kubernetes API.

  Tokens are never logged here; keep it that way.

  ## 401 handling

  A 401 can mean two different things, and only one of them is the user's
  problem. The gateway contract is: a missing, expired or rejected *user* token
  is answered with 401 and the JSON body `{"error": "user_token"}`; any other
  401 means the shared bearer token was refused. They map to different errors:

    * `{:error, :unauthorized}`: the user's token. Send them to login
      (`PortalWeb.Plugs.RequireUser.session_expired/1`).
    * `{:error, :gateway_unauthorized}`: our own configuration is wrong
      (`GATEWAY_TOKEN`). Re-login cannot fix it, so do not redirect to login.
  """

  @doc "Supervisor children: the SSE consumer with polling fallback (skipped in tests)."
  def children do
    if config(:start_event_stream, true), do: [Portal.Gateway.EventStream], else: []
  end

  def list_requests, do: get("/requests")
  def get_request(name), do: get("/requests/" <> URI.encode(name, &URI.char_unreserved?/1))
  def list_provisioned, do: get("/provisioned")
  def list_catalogue, do: get("/catalogue")

  @doc "Is the gateway reachable? `/healthz` needs no token, so this says nothing about `GATEWAY_TOKEN`."
  @spec health() :: :ok | {:error, term()}
  def health do
    case new_request() |> Req.get(url: "/healthz") do
      {:ok, %Req.Response{status: 200}} -> :ok
      {:ok, %Req.Response{status: status}} -> {:error, {:http, status}}
      {:error, reason} -> {:error, {:transport, reason}}
    end
  end

  @doc "Creates a ResourceRequest as the user. `body` is the full object."
  def create_request(body, user_token), do: post("/requests", body, user_token)

  @doc "Appends an approval decision as the user."
  def append_decision(name, decision, user_token) do
    post(
      "/requests/" <> URI.encode(name, &URI.char_unreserved?/1) <> "/decisions",
      decision,
      user_token
    )
  end

  @doc "Base request with the base URL and the shared bearer token."
  def new_request(extra \\ []) do
    [
      base_url: config(:base_url),
      auth: {:bearer, config(:token)},
      retry: false,
      receive_timeout: 10_000
    ]
    |> Keyword.merge(config(:req_options, []))
    |> Keyword.merge(extra)
    |> Req.new()
  end

  defp get(path), do: new_request() |> Req.get(url: path) |> handle()

  defp post(path, body, user_token) when is_binary(user_token) do
    new_request(headers: [{"x-user-token", user_token}])
    |> Req.post(url: path, json: body)
    |> handle()
  end

  defp handle({:ok, %Req.Response{status: status, body: body}}) when status in 200..299,
    do: {:ok, body}

  # The user's token expired or was rejected: the caller must send them to login.
  defp handle({:ok, %Req.Response{status: 401, body: %{"error" => "user_token"}}}),
    do: {:error, :unauthorized}

  defp handle({:ok, %Req.Response{status: 401}}), do: {:error, :gateway_unauthorized}
  defp handle({:ok, %Req.Response{status: 403, body: body}}), do: {:error, {:forbidden, body}}
  defp handle({:ok, %Req.Response{status: 404}}), do: {:error, :not_found}

  defp handle({:ok, %Req.Response{status: status, body: body}}),
    do: {:error, {:http, status, body}}

  defp handle({:error, reason}), do: {:error, {:transport, reason}}

  @doc false
  def config(key, default \\ nil),
    do: Application.get_env(:portal, __MODULE__, []) |> Keyword.get(key, default)
end
