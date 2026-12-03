defmodule PortalWeb.PageControllerTest do
  use PortalWeb.ConnCase

  test "GET / when signed out offers sign in", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ "Sign in"
    refute html =~ "Signed in as"
  end

  test "GET / when signed in shows the user and groups", %{conn: conn} do
    user = %{username: "bob", groups: ["approvers-a"], access_token: "t"}
    id = Portal.SessionStore.put(user, 60)

    html =
      conn
      |> init_test_session(%{session_id: id})
      |> get(~p"/")
      |> html_response(200)

    assert html =~ "Signed in as"
    assert html =~ "bob"
    assert html =~ "approvers-a"
    refute html =~ ~s(value="t")
  end

  test "an unknown session id is treated as signed out", %{conn: conn} do
    html =
      conn
      |> init_test_session(%{session_id: "nope"})
      |> get(~p"/")
      |> html_response(200)

    assert html =~ "Sign in"
  end
end
