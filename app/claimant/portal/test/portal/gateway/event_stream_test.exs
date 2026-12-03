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

  test "an SSE retry cancels the pending poll timer, so poll loops never stack" do
    Req.Test.stub(Portal.Gateway, fn conn ->
      case conn.request_path do
        "/events" -> Plug.Conn.send_resp(conn, 503, "")
        _ -> Req.Test.json(conn, %{"items" => []})
      end
    end)

    original = Application.get_env(:portal, Portal.Gateway)

    # long intervals: only the messages this test sends move things along
    Application.put_env(
      :portal,
      Portal.Gateway,
      Keyword.merge(original, poll_interval_ms: 60_000, sse_retry_ms: 60_000)
    )

    on_exit(fn -> Application.put_env(:portal, Portal.Gateway, original) end)

    pid = start_supervised!(EventStream)

    # first fall-back: one immediate poll and one scheduled timer
    assert_receive {:gateway_snapshot, _}, 2_000
    %{poll_timer: first} = :sys.get_state(pid)
    assert is_integer(Process.read_timer(first))

    # retry SSE; it fails again at once and falls back a second time
    send(pid, :retry_sse)
    assert_receive {:gateway_snapshot, _}, 2_000
    %{poll_timer: second} = :sys.get_state(pid)

    assert second != first
    # the first chain was cancelled, not left running next to the second
    assert Process.read_timer(first) == false
    assert is_integer(Process.read_timer(second))
  end
end
