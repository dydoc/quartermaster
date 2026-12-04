defmodule PortalWeb.LiveUserAuth do
  @moduledoc """
  `on_mount` hook for LiveViews: resolves the opaque session id in the cookie to the
  server-side session (same as `PortalWeb.Plugs.FetchUser` does for controllers) and
  assigns `:current_user`. Anonymous visitors, and expired sessions, are sent to login.

  The OIDC token stays in the session store; LiveView processes read it from
  `socket.assigns.current_user` and must never put it in an assign that is rendered.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [redirect: 2]

  def on_mount(:require_user, _params, session, socket) do
    case Portal.SessionStore.get(session["session_id"]) do
      {:ok, user} ->
        # session_id is the store key (not a credential); kept so a LiveView can end the
        # session when the gateway reports the user's token as expired.
        {:cont,
         socket |> assign(:current_user, user) |> assign(:session_id, session["session_id"])}

      :error ->
        {:halt, redirect(socket, to: "/auth/login")}
    end
  end
end
