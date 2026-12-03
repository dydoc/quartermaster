defmodule PortalWeb.Plugs.StashSessionId do
  @moduledoc """
  Remembers the session id in `conn.private` before a later plug can clear the
  cookie session.

  The logout pipeline uses `protect_from_forgery with: :clear_session`, which
  wipes the cookie when the CSRF token is stale. Without this, the logout
  action would no longer know which server-side session to delete, nor have the
  ID token needed to end the Keycloak session.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts), do: put_private(conn, :portal_session_id, get_session(conn, :session_id))
end
