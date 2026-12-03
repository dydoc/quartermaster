defmodule Portal.Gateway.EventStreamSSETest do
  @moduledoc """
  Exercises the SSE consumer over a real HTTP connection (a local Bandit server
  streaming chunked events), unlike event_stream_test.exs which stubs the
  transport. Proves incremental parsing across chunk boundaries and that the
  shared bearer token is sent.
  """
  use ExUnit.Case, async: false

  alias Portal.Gateway.EventStream

  defmodule SSEPlug do
    @behaviour Plug
    import Plug.Conn

    def init(opts), do: opts

    def call(%{request_path: "/events"} = conn, _opts) do
      if get_req_header(conn, "authorization") == ["Bearer sse-test-token"] do
        conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)

        # one event deliberately split across two chunks, plus a keep-alive comment
        {:ok, conn} = chunk(conn, "event: request\ndata: {\"na")
        Process.sleep(50)

        {:ok, conn} =
          chunk(
            conn,
            "me\":\"r1\"}\n\n: keep-alive\n\nevent: provisioned\ndata: {\"name\":\"p1\"}\n\n"
          )

        # keep the stream open until the test is done
        Process.sleep(2_000)
        conn
      else
        send_resp(conn, 401, "")
      end
    end

    def call(conn, _opts), do: send_resp(conn, 404, "")
  end

  setup do
    {:ok, server} =
      start_supervised({Bandit, plug: SSEPlug, port: 0, ip: :loopback, startup_log: false})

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

  test "rebroadcasts events across chunk boundaries and reports :sse mode" do
    start_supervised!(EventStream)

    assert_receive {:gateway_event, %{event: "request", data: %{"name" => "r1"}}}, 3_000
    assert_receive {:gateway_event, %{event: "provisioned", data: %{"name" => "p1"}}}, 3_000
    assert EventStream.mode() == :sse
  end
end
