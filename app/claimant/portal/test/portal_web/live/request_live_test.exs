defmodule PortalWeb.RequestLiveTest do
  use PortalWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup {Req.Test, :set_req_test_to_shared}

  defp sign_in(conn) do
    user = %{username: "alice", email: "a@example.test", groups: [], access_token: "tok"}
    id = Portal.SessionStore.put(user, 60)
    init_test_session(conn, %{session_id: id})
  end

  defp rr(name, phase) do
    %{
      "metadata" => %{"name" => name},
      "spec" => %{"resourceType" => "demo-resource", "requester" => "alice"},
      "status" => %{"phase" => phase}
    }
  end

  test "anonymous visitors are sent to login", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/auth/login"}}} = live(conn, ~p"/requests")
  end

  test "lists requests from the gateway", %{conn: conn} do
    Req.Test.stub(Portal.Gateway, fn conn ->
      assert conn.request_path == "/requests"
      Req.Test.json(conn, %{"items" => [rr("rr-b", "pending"), rr("rr-a", "approved")]})
    end)

    {:ok, view, _} = live(sign_in(conn), ~p"/requests")
    assert has_element?(view, "#request-rr-a", "approved")
    assert has_element?(view, "#request-rr-b", "pending")
  end

  test "an unavailable gateway shows an error", %{conn: conn} do
    Req.Test.stub(Portal.Gateway, &Plug.Conn.send_resp(&1, 500, "boom"))
    {:ok, view, _} = live(sign_in(conn), ~p"/requests")
    assert has_element?(view, "#requests-error")
  end

  describe "gateway badge" do
    setup do
      old = Application.get_env(:portal, Portal.Gateway)
      Application.put_env(:portal, Portal.Gateway, Keyword.put(old, :health_check, true))
      on_exit(fn -> Application.put_env(:portal, Portal.Gateway, old) end)
    end

    defp stub_health(status) do
      Req.Test.stub(Portal.Gateway, fn conn ->
        case conn.request_path do
          "/healthz" -> Plug.Conn.send_resp(conn, status, "x")
          _ -> Req.Test.json(conn, %{"items" => []})
        end
      end)
    end

    test "shows the gateway as reachable", %{conn: conn} do
      stub_health(200)
      {:ok, view, _} = live(sign_in(conn), ~p"/requests")
      assert has_element?(view, "#gateway-status .badge-success")
    end

    test "shows the gateway as down", %{conn: conn} do
      stub_health(503)
      {:ok, view, _} = live(sign_in(conn), ~p"/requests")
      assert has_element?(view, "#gateway-status .badge-error", "down")
    end
  end
end
