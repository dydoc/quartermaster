defmodule PortalWeb.Plugs.RequireUser do
  @moduledoc """
  Sends anonymous visitors to login. Use after `PortalWeb.Plugs.FetchUser`.

  Also exposes `session_expired/1` for controllers: when the gateway answers
  `{:error, :unauthorized}` (the user's token expired or was rejected) the
  session is useless, so drop it and send the user back through login. There is
  no refresh-token handling by design (ADR 0001).
  """
  import Plug.Conn
  import Phoenix.Controller

  def init(opts), do: opts

  def call(%{assigns: %{current_user: user}} = conn, _opts) when is_map(user), do: conn
  def call(conn, _opts), do: conn |> redirect(to: "/auth/login") |> halt()

  @doc "Drop the user's session and redirect to login with a notice. Halts the conn."
  @spec session_expired(Plug.Conn.t()) :: Plug.Conn.t()
  def session_expired(conn) do
    Portal.SessionStore.delete(get_session(conn, :session_id))

    conn
    |> delete_session(:session_id)
    |> put_flash(:error, "Your session expired. Please sign in again.")
    |> redirect(to: "/auth/login")
    |> halt()
  end
end
