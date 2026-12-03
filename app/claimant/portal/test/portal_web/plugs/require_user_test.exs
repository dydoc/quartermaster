defmodule PortalWeb.Plugs.RequireUserTest do
  use PortalWeb.ConnCase

  alias PortalWeb.Plugs.RequireUser

  defp browser_conn(conn) do
    conn
    |> Plug.Test.init_test_session(%{})
    |> Phoenix.ConnTest.fetch_flash()
  end

  test "lets a signed-in user through" do
    conn =
      build_conn()
      |> browser_conn()
      |> Plug.Conn.assign(:current_user, %{username: "bob"})
      |> RequireUser.call([])

    refute conn.halted
  end

  test "sends an anonymous visitor to login" do
    conn =
      build_conn()
      |> browser_conn()
      |> Plug.Conn.assign(:current_user, nil)
      |> RequireUser.call([])

    assert conn.halted
    assert redirected_to(conn) == "/auth/login"
  end

  test "session_expired/1 removes the server-side session and redirects to login" do
    id = Portal.SessionStore.put(%{username: "bob"}, 60)

    conn =
      build_conn()
      |> browser_conn()
      |> Plug.Conn.put_session(:session_id, id)
      |> RequireUser.session_expired()

    assert conn.halted
    assert redirected_to(conn) == "/auth/login"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "expired"
    assert :error = Portal.SessionStore.get(id)
    assert Plug.Conn.get_session(conn, :session_id) == nil
  end
end
