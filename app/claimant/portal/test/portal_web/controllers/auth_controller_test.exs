defmodule PortalWeb.AuthControllerTest do
  use PortalWeb.ConnCase

  # ConnTest skips CSRF checks by default; these tests need the real check.
  defp with_csrf_enforced(conn),
    do: Plug.Conn.put_private(conn, :plug_skip_csrf_protection, false)

  test "logout with a stale/invalid CSRF token still ends up signed out, not a 403", %{conn: conn} do
    id = Portal.SessionStore.put(%{username: "bob", groups: [], access_token: "t"}, 60)

    conn =
      conn
      |> init_test_session(%{session_id: id})
      |> with_csrf_enforced()
      |> delete(~p"/auth/logout", %{"_csrf_token" => "stale"})

    assert redirected_to(conn) == "/"
  end

  test "logout without any session is harmless", %{conn: conn} do
    conn = conn |> with_csrf_enforced() |> delete(~p"/auth/logout", %{"_csrf_token" => "stale"})
    assert redirected_to(conn) == "/"
  end

  test "logout with a valid session removes it server-side", %{conn: conn} do
    id = Portal.SessionStore.put(%{username: "bob", groups: [], access_token: "t"}, 60)

    conn = conn |> init_test_session(%{session_id: id}) |> delete(~p"/auth/logout")

    assert redirected_to(conn) == "/"
    assert :error = Portal.SessionStore.get(id)
  end

  test "a stale CSRF token on a live session still deletes the server-side session", %{conn: conn} do
    id =
      Portal.SessionStore.put(
        %{username: "bob", groups: [], access_token: "t", id_token: "id.jwt"},
        60
      )

    conn =
      conn
      |> init_test_session(%{session_id: id})
      |> with_csrf_enforced()
      |> delete(~p"/auth/logout", %{"_csrf_token" => "stale"})

    # the CSRF plug cleared the cookie, but the store entry (and its token) must go too
    assert :error = Portal.SessionStore.get(id)
    # no OIDC provider in tests: degrades to a local logout instead of crashing
    assert redirected_to(conn) == "/"
  end
end
