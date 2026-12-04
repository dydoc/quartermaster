defmodule PortalWeb.CatalogueLive.Index do
  @moduledoc "Lists the resource types a user can request."
  use PortalWeb, :live_view

  require Logger

  @impl true
  def mount(_params, _session, socket) do
    socket =
      case Portal.Catalogue.list() do
        {:ok, entries} ->
          assign(socket, entries: entries, error: nil)

        {:error, reason} ->
          Logger.warning("catalogue unavailable: #{inspect(reason, limit: 3)}")
          assign(socket, entries: [], error: "The catalogue is unavailable right now.")
      end

    {:ok, assign(socket, page_title: "Catalogue")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} gateway_status={@gateway_status}>
      <h1 class="text-2xl font-semibold">Catalogue</h1>
      <p class="opacity-70">Pick a resource type to request.</p>

      <p :if={@error} id="catalogue-error" role="alert" class="text-error">{@error}</p>

      <p :if={@entries == [] and is_nil(@error)} id="catalogue-empty" class="opacity-70">
        Nothing is available to request yet.
      </p>

      <ul id="catalogue" class="space-y-3">
        <li
          :for={entry <- @entries}
          id={"catalogue-#{entry.name}"}
          class="rounded-lg border border-base-300 p-4 transition hover:shadow-md"
        >
          <div class="flex items-start justify-between gap-4">
            <div class="space-y-1">
              <h2 class="font-medium">{entry.display_name}</h2>
              <p :if={entry.description} class="text-sm opacity-70">{entry.description}</p>
            </div>
            <.link navigate={~p"/catalogue/#{entry.name}"} class="btn btn-primary btn-sm">
              Request
            </.link>
          </div>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
