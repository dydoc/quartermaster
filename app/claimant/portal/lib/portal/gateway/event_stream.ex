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

  def topic, do: @topic

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "`:sse` or `:polling`, for tests and diagnostics."
  def mode, do: GenServer.call(__MODULE__, :mode)

  @impl true
  def init(_opts) do
    # task: the SSE reader. poll_timer: the single pending :poll timer.
    # poll_task: the poll in flight (at most one, so a slow gateway can't pile up requests).
    state = %{mode: :connecting, task: nil, poll_timer: nil, poll_task: nil}
    {:ok, state, {:continue, :connect}}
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
    {:noreply, state |> start_poll() |> schedule_poll()}
  end

  def handle_info(:retry_sse, %{mode: :polling} = state), do: {:noreply, start_sse(state)}

  # the poll task finished (reply message) or died
  def handle_info({ref, _result}, %{poll_task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, %{state | poll_task: nil}}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{poll_task: %Task{ref: ref}} = state),
    do: {:noreply, %{state | poll_task: nil}}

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

    # SSE takes over: stop polling so the loops can never stack up
    %{cancel_poll_timer(state) | task: {pid, ref}, mode: :connecting}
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
    Process.send_after(self(), :retry_sse, Gateway.config(:sse_retry_ms, 30_000))

    %{state | mode: :polling}
    |> start_poll()
    |> schedule_poll()
  end

  # Runs a poll in a task so a slow gateway cannot block this process (and its
  # callers, e.g. mode/0). Skipped while the previous poll is still in flight.
  defp start_poll(%{poll_task: nil} = state),
    do: %{state | poll_task: Task.async(&poll/0)}

  defp start_poll(state), do: state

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
  rescue
    error -> Logger.warning("gateway poll crashed: #{Exception.message(error)}")
  end

  # k8s list responses are %{"items" => [...]}
  defp items(%{"items" => items}) when is_list(items), do: items
  defp items(list) when is_list(list), do: list
  defp items(_), do: []

  # Always cancels the previous timer first: there is exactly one poll chain.
  defp schedule_poll(state) do
    state = cancel_poll_timer(state)
    timer = Process.send_after(self(), :poll, Gateway.config(:poll_interval_ms, 2000))
    %{state | poll_timer: timer}
  end

  defp cancel_poll_timer(%{poll_timer: nil} = state), do: state

  defp cancel_poll_timer(%{poll_timer: timer} = state) do
    Process.cancel_timer(timer)
    %{state | poll_timer: nil}
  end
end
