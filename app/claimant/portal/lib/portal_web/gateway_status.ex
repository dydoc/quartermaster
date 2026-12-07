defmodule PortalWeb.GatewayStatus do
  @moduledoc """
  `on_mount` hook: keeps `:gateway_status` (`%{health: :up | :down | :unchecked, mode: ...}`)
  fresh on every LiveView, re-checking `/healthz` every #{10} seconds while connected.

  `health_check: false` in the `Portal.Gateway` config (tests) skips the HTTP call.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  @interval :timer.seconds(10)

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :gateway_status, @interval)

    {:cont,
     socket
     |> assign(:gateway_status, check())
     |> attach_hook(:gateway_status, :handle_info, &refresh/2)}
  end

  defp refresh(:gateway_status, socket) do
    Process.send_after(self(), :gateway_status, @interval)
    {:halt, assign(socket, :gateway_status, check())}
  end

  defp refresh(_other, socket), do: {:cont, socket}

  @doc false
  def check do
    health =
      cond do
        not Portal.Gateway.config(:health_check, true) -> :unchecked
        Portal.Gateway.health() == :ok -> :up
        true -> :down
      end

    %{health: health, mode: event_stream_mode()}
  end

  # The EventStream is not started in tests, and may be restarting.
  defp event_stream_mode do
    Portal.Gateway.EventStream.mode()
  catch
    :exit, _ -> nil
  end
end
