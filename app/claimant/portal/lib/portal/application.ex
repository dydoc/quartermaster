defmodule Portal.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        PortalWeb.Telemetry,
        {DNSCluster, query: Application.get_env(:portal, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Portal.PubSub},
        Portal.SessionStore
      ] ++
        Portal.Auth.children() ++
        Portal.Gateway.children() ++
        [
          # Start to serve requests, typically the last entry
          PortalWeb.Endpoint
        ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Portal.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    PortalWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
