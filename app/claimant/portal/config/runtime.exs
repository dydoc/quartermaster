import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/portal start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :portal, PortalWeb.Endpoint, server: true
end

# Port 8000 matches the redirect URI registered for the Keycloak client
# `claimant` in dev/idp/realm.json.
config :portal, PortalWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "8000"))]

# Local-dev defaults exist only outside prod. In prod every one of these must be
# set explicitly, so a dev default (localhost URLs, the dev gateway token) can
# never be used by accident.
env_or_dev_default = fn name, dev_default ->
  if config_env() == :prod,
    do: System.fetch_env!(name),
    else: System.get_env(name, dev_default)
end

# OIDC (Keycloak "portal" realm). Public client with PKCE, so no secret.
# The issuer must be reachable by the browser and match the token `iss`.
config :portal, Portal.Auth,
  issuer: env_or_dev_default.("OIDC_ISSUER", "https://qm-keycloak:8443/realms/portal"),
  client_id: env_or_dev_default.("OIDC_CLIENT_ID", "claimant"),
  redirect_uri: env_or_dev_default.("OIDC_REDIRECT_URI", "http://localhost:8000/auth/callback"),
  groups_claim: System.get_env("OIDC_GROUPS_CLAIM", "groups"),
  # Where Keycloak sends the browser after logout. It must match, exactly, a URI
  # registered on the client (post.logout.redirect.uris in dev/idp/realm.json);
  # otherwise Keycloak shows its own "logged out" page. Unset = no redirect.
  post_logout_redirect_uri:
    System.get_env(
      "OIDC_POST_LOGOUT_REDIRECT_URI",
      if(config_env() == :dev, do: "http://localhost:8000/")
    ),
  # PEM file with the CA that signed Keycloak's certificate, for a private CA (dev:
  # `make pki` in dev/). Unset = the system trust store. Dev falls back to the repo's
  # dev CA when `make pki` has created it.
  ca_file:
    System.get_env("OIDC_CA_FILE") ||
      if(config_env() == :dev,
        do:
          Path.expand("../../../../dev/.pki/ca.crt", __DIR__)
          |> then(&if(File.exists?(&1), do: &1))
      ),
  # oidcc refuses http endpoints unless told otherwise. The dev Keycloak is https now,
  # but an old http one (or a local stub) may still be used. Never enabled outside dev.
  allow_insecure_http: config_env() == :dev

# K8s gateway. The dev token is a throwaway; prod requires GATEWAY_TOKEN.
config :portal, Portal.Gateway,
  base_url: env_or_dev_default.("GATEWAY_URL", "http://localhost:8090"),
  token: env_or_dev_default.("GATEWAY_TOKEN", "dev-gateway-token"),
  poll_interval_ms: String.to_integer(System.get_env("GATEWAY_POLL_MS", "2000"))

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :portal, PortalWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/portal_web/router\.ex$"E,
        ~r"lib/portal_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.fetch_env!("PHX_HOST")

  config :portal, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :portal, PortalWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :portal, PortalWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :portal, PortalWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
