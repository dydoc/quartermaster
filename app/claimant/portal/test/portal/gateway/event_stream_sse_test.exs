defmodule Portal.Gateway.EventStreamSSETest do
  @moduledoc """
  Exercises the SSE consumer over a real HTTP connection (a local Bandit server
  streaming chunked events), unlike event_stream_test.exs which stubs the
  transport. Proves events are rebroadcast over a real connection and that the
  shared bearer token is sent. Parsing across chunk boundaries is covered
  deterministically in sse_test.exs, since TCP does not guarantee that two
  writes arrive as two reads.
  """
  use ExUnit.Case, async: false

  alias Portal.Gateway.EventStream

  defmodule SSEPlug do
    @behaviour Plug
    import Plug.Conn

    def init(test_pid), do: test_pid

    def call(%{request_path: "/events"} = conn, test_pid) do
      if get_req_header(conn, "authorization") == ["Bearer sse-test-token"] do
        conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)

        {:ok, conn} = chunk(conn, "event: request\ndata: {\"name\":\"r1\"}\n\n")

        {:ok, conn} =
          chunk(conn, ": keep-alive\n\nevent: provisioned\ndata: {\"name\":\"p1\"}\n\n")

        # keep the stream open until the test says it is done
        send(test_pid, {:events_sent, self()})

        receive do
          :stop -> :ok
        end

        conn
      else
        send_resp(conn, 401, "")
      end
    end

    def call(conn, _test_pid), do: send_resp(conn, 404, "")
  end

  setup do
    {:ok, server} =
      start_supervised(
        {Bandit, plug: {SSEPlug, self()}, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    original = Application.get_env(:portal, Portal.Gateway)

    Application.put_env(
      :portal,
      Portal.Gateway,
      base_url: "http://127.0.0.1:#{port}",
      token: "sse-test-token",
      start_event_stream: false,
      poll_interval_ms: 60_000
    )

    on_exit(fn -> Application.put_env(:portal, Portal.Gateway, original) end)

    Phoenix.PubSub.subscribe(Portal.PubSub, EventStream.topic())
    :ok
  end

  test "rebroadcasts streamed events over a real connection and reports :sse mode" do
    start_supervised!(EventStream)

    assert_receive {:gateway_event, %{event: "request", data: %{"name" => "r1"}}}, 3_000
    assert_receive {:gateway_event, %{event: "provisioned", data: %{"name" => "p1"}}}, 3_000
    assert EventStream.mode() == :sse

    # let the server-side handler finish so shutdown is immediate
    assert_receive {:events_sent, handler}
    send(handler, :stop)
  end
end
