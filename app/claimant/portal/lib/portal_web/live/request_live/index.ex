defmodule PortalWeb.RequestLive.Index do
  @moduledoc "Lists ResourceRequests as the gateway reports them."
  use PortalWeb, :live_view

  require Logger

  @impl true
  def mount(_params, _session, socket) do
    socket =
      case Portal.RequestSummary.list() do
        {:ok, requests} ->
          assign(socket, requests: requests, error: nil)

        {:error, reason} ->
          Logger.warning("requests unavailable: #{inspect(reason, limit: 3)}")
          assign(socket, requests: [], error: "Requests are unavailable right now.")
      end

    {:ok, assign(socket, page_title: "Requests")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} gateway_status={@gateway_status}>
      <h1 class="text-2xl font-semibold">Requests</h1>

      <p :if={@error} id="requests-error" role="alert" class="text-error">{@error}</p>

      <p :if={@requests == [] and is_nil(@error)} id="requests-empty" class="opacity-70">
        No requests yet.
      </p>

      <table :if={@requests != []} id="requests" class="table">
        <thead>
          <tr>
            <th>Name</th>
            <th>Type</th>
            <th>Requester</th>
            <th>Phase</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={r <- @requests} id={"request-#{r.name}"}>
            <td>{r.name}</td>
            <td>{r.resource_type}</td>
            <td>{r.requester}</td>
            <td><span class="badge badge-sm">{r.phase}</span></td>
          </tr>
        </tbody>
      </table>
    </Layouts.app>
    """
  end
end
