defmodule Portal.Gateway.EventStreamTest do
  # shared Req.Test stubs: the GenServer and its task run in other processes
  use ExUnit.Case, async: false

  alias Portal.Gateway.EventStream

  setup do
    Req.Test.set_req_test_to_shared(%{})
    Phoenix.PubSub.subscribe(Portal.PubSub, EventStream.topic())
    :ok
  end

  test "falls back to polling the list endpoints when SSE is unavailable" do
    Req.Test.stub(Portal.Gateway, fn conn ->
      case conn.request_path do
        "/events" -> Plug.Conn.send_resp(conn, 503, "")
        "/requests" -> Req.Test.json(conn, %{"items" => [%{"metadata" => %{"name" => "r1"}}]})
        "/provisioned" -> Req.Test.json(conn, %{"items" => []})
      end
    end)

    start_supervised!(EventStream)

    assert_receive {:gateway_snapshot,
                    %{requests: [%{"metadata" => %{"name" => "r1"}}], provisioned: []}},
                   2_000

    assert EventStream.mode() == :polling
  end
end
