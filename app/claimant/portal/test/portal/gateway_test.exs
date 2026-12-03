defmodule Portal.GatewayTest do
  use ExUnit.Case, async: true

  alias Portal.Gateway

  test "reads send the shared bearer token and no user token" do
    Req.Test.stub(Gateway, fn conn ->
      assert ["Bearer " <> _] = Plug.Conn.get_req_header(conn, "authorization")
      assert [] = Plug.Conn.get_req_header(conn, "x-user-token")
      Req.Test.json(conn, %{"items" => [%{"metadata" => %{"name" => "r1"}}]})
    end)

    assert {:ok, %{"items" => [_]}} = Gateway.list_requests()
  end

  test "writes forward the user token in X-User-Token" do
    Req.Test.stub(Gateway, fn conn ->
      assert ["user-jwt"] = Plug.Conn.get_req_header(conn, "x-user-token")
      assert conn.method == "POST"
      assert conn.request_path == "/requests/r1/decisions"

      conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"ok" => true})
    end)

    assert {:ok, _} = Gateway.append_decision("r1", %{"decision" => "approved"}, "user-jwt")
  end

  test "maps 401 to :unauthorized so the UI can send the user to login" do
    Req.Test.stub(Gateway, fn conn -> Plug.Conn.send_resp(conn, 401, "") end)
    assert {:error, :unauthorized} = Gateway.create_request(%{}, "expired")
  end

  test "maps 404 and server errors" do
    Req.Test.stub(Gateway, fn conn -> Plug.Conn.send_resp(conn, 404, "") end)
    assert {:error, :not_found} = Gateway.get_request("missing")

    Req.Test.stub(Gateway, fn conn -> Plug.Conn.send_resp(conn, 500, "boom") end)
    assert {:error, {:http, 500, _}} = Gateway.list_catalogue()
  end

  test "request names are path-encoded" do
    Req.Test.stub(Gateway, fn conn ->
      assert conn.request_path == "/requests/a%2Fb"
      Req.Test.json(conn, %{})
    end)

    assert {:ok, _} = Gateway.get_request("a/b")
  end
end
