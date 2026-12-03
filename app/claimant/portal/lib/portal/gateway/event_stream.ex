defmodule Portal.Gateway.EventStream do
  @moduledoc """
  Consumes the gateway's `GET /events` SSE stream and rebroadcasts on
  `Phoenix.PubSub` (topic `#{inspect("gateway:events")}`).

  Messages:
    * `{:gateway_event, %{event: type, data: decoded_json_or_string}}` from SSE
    * `{:gateway_snapshot, %{requests: list, provisioned: list}}` from the polling fallback

  If SSE cannot connect or drops, this falls back to polling the list
  endpoints every `poll_interval_ms` and retries SSE periodically.

  IMPORTANT: the gateway streams every object (it reads with its own service
  account). Subscribers, including LiveViews, MUST filter per user before
  showing anything. Never forward these messages to a browser as they are.
  """
  use GenServer

  require Logger
  alias Portal.Gateway
  alias Portal.Gateway.SSE

  @topic "gateway:events"
  @sse_retry_ms 30_000

  def topic, do: @topic

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "`:sse` or `:polling`, for tests and diagnostics."
  def mode, do: GenServer.call(__MODULE__, :mode)

  @impl true
  def init(_opts) do
    {:ok, %{mode: :connecting, task: nil}, {:continue, :connect}}
  end

  @impl true
  def handle_continue(:connect, state), do: {:noreply, start_sse(state)}

  @impl true
  def handle_call(:mode, _from, state), do: {:reply, state.mode, state}

  @impl true
  def handle_info({:sse_ready, ref}, %{task: {_, ref}} = state),
    do: {:noreply, %{state | mode: :sse}}

  def handle_info({:sse_ended, ref, reason}, %{task: {_, ref}} = state) do
    Logger.warning("gateway SSE ended (#{inspect(reason, limit: 3)}); polling instead")
    {:noreply, fall_back(%{state | task: nil})}
  end

  def handle_info(:poll, %{mode: :polling} = state) do
    poll()
    schedule_poll()
    {:noreply, state}
  end

  def handle_info(:retry_sse, %{mode: :polling} = state), do: {:noreply, start_sse(state)}

  # stale messages from an earlier attempt, or timers after a mode change
  def handle_info(_other, state), do: {:noreply, state}

  defp start_sse(state) do
    parent = self()
    ref = make_ref()

    {:ok, pid} =
      Task.start_link(fn ->
        reason = stream(parent, ref)
        send(parent, {:sse_ended, ref, reason})
      end)

    %{state | task: {pid, ref}, mode: :connecting}
  end

  defp stream(parent, ref) do
    acc = fn {:data, data}, {req, resp} ->
      if resp.status == 200 do
        if resp.private[:sse_ready] != true, do: send(parent, {:sse_ready, ref})
        {events, rest} = SSE.parse(resp.private[:sse_buffer] || "", data)
        Enum.each(events, &broadcast/1)

        resp =
          resp
          |> Req.Response.put_private(:sse_ready, true)
          |> Req.Response.put_private(:sse_buffer, rest)

        {:cont, {req, resp}}
      else
        {:halt, {req, resp}}
      end
    end

    case Gateway.new_request(
           receive_timeout: :infinity,
           headers: [{"accept", "text/event-stream"}]
         )
         |> Req.get(url: "/events", into: acc) do
      {:ok, %Req.Response{status: 200}} -> :closed
      {:ok, %Req.Response{status: status}} -> {:http, status}
      {:error, reason} -> {:transport, reason}
    end
  end

  defp broadcast(%{event: type, data: data}) do
    decoded =
      case Jason.decode(data) do
        {:ok, json} -> json
        {:error, _} -> data
      end

    Phoenix.PubSub.broadcast(
      Portal.PubSub,
      @topic,
      {:gateway_event, %{event: type, data: decoded}}
    )
  end

  defp fall_back(state) do
    poll()
    schedule_poll()
    Process.send_after(self(), :retry_sse, @sse_retry_ms)
    %{state | mode: :polling}
  end

  defp poll do
    with {:ok, requests} <- Gateway.list_requests(),
         {:ok, provisioned} <- Gateway.list_provisioned() do
      Phoenix.PubSub.broadcast(
        Portal.PubSub,
        @topic,
        {:gateway_snapshot, %{requests: items(requests), provisioned: items(provisioned)}}
      )
    else
      {:error, reason} -> Logger.warning("gateway poll failed: #{inspect(reason, limit: 3)}")
    end
  end

  # k8s list responses are %{"items" => [...]}
  defp items(%{"items" => items}) when is_list(items), do: items
  defp items(list) when is_list(list), do: list
  defp items(_), do: []

  defp schedule_poll,
    do: Process.send_after(self(), :poll, Gateway.config(:poll_interval_ms, 2000))
end
