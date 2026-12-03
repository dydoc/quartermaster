defmodule PortalWeb.Plugs.FetchUser do
  @moduledoc """
  Resolves the opaque session id in the cookie to the server-side session and
  assigns `:current_user` (or `nil`). An expired or unknown session is dropped,
  so the user is sent back through login.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    session_id = get_session(conn, :session_id)

    case Portal.SessionStore.get(session_id) do
      {:ok, user} ->
        assign(conn, :current_user, user)

      :error ->
        conn = if session_id, do: delete_session(conn, :session_id), else: conn
        assign(conn, :current_user, nil)
    end
  end
end
