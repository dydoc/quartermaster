defmodule PortalWeb.AuthController do
  use PortalWeb, :controller

  require Logger

  def login(conn, _params) do
    case Portal.Auth.start_login() do
      {:ok, url, pending} ->
        conn
        |> put_session(:pending_login, pending)
        |> redirect(external: url)

      {:error, reason} ->
        Logger.error("OIDC login could not start: #{inspect(reason)}")

        conn
        |> put_flash(:error, "Login is unavailable right now.")
        |> redirect(to: ~p"/")
    end
  end

  def callback(conn, %{"code" => code, "state" => state}) do
    pending = get_session(conn, :pending_login)

    case Portal.Auth.finish_login(code, state, pending) do
      {:ok, user, ttl} ->
        session_id = Portal.SessionStore.put(user, ttl)

        conn
        # a fresh session id on login prevents session fixation
        |> configure_session(renew: true)
        |> delete_session(:pending_login)
        |> put_session(:session_id, session_id)
        |> redirect(to: ~p"/")

      {:error, reason} ->
        # never log the code, tokens or claims
        Logger.warning("OIDC callback failed: #{inspect(reason, limit: 3)}")

        conn
        |> delete_session(:pending_login)
        |> put_flash(:error, "Login failed. Please try again.")
        |> redirect(to: ~p"/")
    end
  end

  def callback(conn, _params) do
    conn
    |> delete_session(:pending_login)
    |> put_flash(:error, "Login failed. Please try again.")
    |> redirect(to: ~p"/")
  end

  def logout(conn, _params) do
    # Taken before the CSRF plug could clear the cookie session, so a stale or
    # invalid CSRF token still ends the server-side session and the Keycloak one.
    session_id = conn.private[:portal_session_id]

    # read before deleting: the ID token is the hint Keycloak needs
    user =
      case Portal.SessionStore.get(session_id) do
        {:ok, user} -> user
        :error -> nil
      end

    Portal.SessionStore.delete(session_id)
    conn = configure_session(conn, drop: true)

    # End the Keycloak (SSO) session too, otherwise the next sign-in is
    # silently reused. Fall back to a local-only logout if that is not possible.
    case Portal.Auth.logout_url(user) do
      {:ok, url} -> redirect(conn, external: url)
      :error -> redirect(conn, to: ~p"/")
    end
  end
end
