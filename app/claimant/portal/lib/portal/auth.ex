defmodule Portal.Auth do
  @moduledoc """
  OIDC authorization-code flow against Keycloak (public client, PKCE S256).

  `oidcc` generates the PKCE challenge, sends `state` and `nonce`, and on
  token exchange validates the ID token signature, `iss`, `aud`, `exp` and
  the `nonce`. We only keep the per-login secrets (state, nonce, PKCE
  verifier) in the short-lived Phoenix session cookie between the redirect
  and the callback.
  """

  @provider Portal.OidcProvider
  # profile and email are default scopes of the `claimant` client (see
  # dev/idp/realm.json), so Keycloak adds them to every token without being
  # asked. Only ask for what is not a default.
  @scopes ["openid", "groups"]
  @min_ttl 60

  @doc "Supervisor children: the provider discovery/JWKS worker (skipped in tests)."
  def children do
    if config(:start_provider, true) do
      [{Oidcc.ProviderConfiguration.Worker, worker_opts()}]
    else
      []
    end
  end

  defp worker_opts do
    # Keycloak does not list "none" under token_endpoint_auth_methods_supported
    # even though public clients (our `claimant`, PKCE S256) use it, so
    # oidcc would answer :no_supported_auth_method. Declare it ourselves.
    quirks = %{
      document_overrides: %{
        "token_endpoint_auth_methods_supported" => ["none"]
      }
    }

    # oidcc rejects non-https provider endpoints. Dev Keycloak is plain http
    # on localhost, so this opt-out is only ever enabled in the dev env
    # (see config/runtime.exs). It must stay false everywhere else.
    quirks =
      if config(:allow_insecure_http, false),
        do: Map.put(quirks, :allow_unsafe_http, true),
        else: quirks

    %{
      issuer: config(:issuer),
      name: @provider,
      provider_configuration_opts: %{quirks: quirks, request_opts: request_opts()}
    }
  end

  @doc false
  # HTTP options for every request oidcc makes to Keycloak (discovery, JWKS, token).
  # With `ca_file` set, only that CA is trusted for Keycloak, and the certificate must
  # still match the host name. Unset leaves oidcc's default (system trust store).
  # A configured file that does not exist is a startup error, not a silent fallback.
  def request_opts do
    case config(:ca_file) do
      nil ->
        %{}

      path ->
        File.exists?(path) ||
          raise "OIDC_CA_FILE #{inspect(path)} does not exist (dev: run `make pki` in dev/)"

        %{ssl: [verify: :verify_peer, cacertfile: String.to_charlist(path)]}
    end
  end

  @doc """
  Starts a login. Returns the provider URL and the secrets that must be
  remembered (in the session cookie) until the callback.
  """
  @spec start_login() :: {:ok, String.t(), map()} | {:error, term()}
  def start_login do
    state = random()
    nonce = random()
    verifier = random()

    opts = %{
      redirect_uri: config(:redirect_uri),
      scopes: @scopes,
      state: state,
      nonce: nonce,
      pkce_verifier: verifier,
      require_pkce: true
    }

    case Oidcc.create_redirect_url(@provider, config(:client_id), :unauthenticated, opts) do
      {:ok, url} ->
        {:ok, IO.iodata_to_binary(url), %{state: state, nonce: nonce, verifier: verifier}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Completes a login: checks `state`, exchanges the code, and returns the
  session data to store server-side plus its lifetime in seconds.
  """
  @spec finish_login(String.t(), String.t(), map() | nil) ::
          {:ok, map(), pos_integer()} | {:error, term()}
  def finish_login(code, returned_state, %{state: state, nonce: nonce, verifier: verifier})
      when is_binary(code) and is_binary(returned_state) do
    if Plug.Crypto.secure_compare(returned_state, state) do
      opts = %{
        redirect_uri: config(:redirect_uri),
        nonce: nonce,
        pkce_verifier: verifier,
        require_pkce: true,
        request_opts: request_opts()
      }

      with {:ok, token} <-
             Oidcc.retrieve_token(code, @provider, config(:client_id), :unauthenticated, opts) do
        {:ok, session_data(token), ttl(token)}
      end
    else
      {:error, :state_mismatch}
    end
  end

  def finish_login(_code, _state, _pending), do: {:error, :no_pending_login}

  @doc "Session data derived from a token. Public so tests can build it from claims."
  def session_data(%{id: %{token: id_token, claims: claims}, access: %{token: access_token}}) do
    claims |> user_from_claims(access_token) |> Map.put(:id_token, id_token)
  end

  @doc """
  URL that ends the Keycloak session (RP-initiated logout). Without it, signing
  out of the portal would leave the SSO session alive and the next sign-in would
  silently reuse it. Returns `:error` if there is no ID token or the provider
  has no end-session endpoint; callers then fall back to a local logout.
  """
  @spec logout_url(map() | nil) :: {:ok, String.t()} | :error
  def logout_url(%{id_token: id_token}) when is_binary(id_token) do
    opts =
      case config(:post_logout_redirect_uri) do
        nil -> %{}
        uri -> %{post_logout_redirect_uri: uri}
      end

    case initiate_logout(id_token, opts) do
      {:ok, url} -> {:ok, IO.iodata_to_binary(url)}
      {:error, _} -> :error
    end
  end

  def logout_url(_), do: :error

  # The provider worker may not be running (still starting, crashed, or tests):
  # a failed logout URL must degrade to a local logout, never crash the request.
  defp initiate_logout(id_token, opts) do
    Oidcc.initiate_logout_url(id_token, @provider, config(:client_id), opts)
  catch
    :exit, _ -> {:error, :provider_unavailable}
  end

  def user_from_claims(claims, access_token) do
    %{
      sub: claims["sub"],
      username: claims["preferred_username"] || claims["sub"],
      email: claims["email"],
      groups: List.wrap(claims[config(:groups_claim, "groups")]),
      access_token: access_token
    }
  end

  defp ttl(%{access: %{expires: expires}}) when is_integer(expires) and expires > 0,
    do: max(expires, @min_ttl)

  defp ttl(_), do: 300

  defp random, do: :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

  defp config(key, default \\ nil),
    do: Application.get_env(:portal, __MODULE__, []) |> Keyword.get(key, default)
end
