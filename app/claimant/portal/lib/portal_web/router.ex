defmodule PortalWeb.Router do
  use PortalWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {PortalWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug PortalWeb.Plugs.FetchUser
  end

  # Same as :browser, except that a bad or stale CSRF token clears the session
  # instead of answering 403. A stale page (back button, second tab, double
  # click) sending a logout after the session is already gone should just end
  # up signed out, not on an error page.
  pipeline :browser_logout do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {PortalWeb.Layouts, :root}
    # must run before the CSRF check, which may clear the session
    plug PortalWeb.Plugs.StashSessionId
    plug :protect_from_forgery, with: :clear_session
    plug :put_secure_browser_headers
    plug PortalWeb.Plugs.FetchUser
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", PortalWeb do
    pipe_through :browser

    get "/", PageController, :home

    get "/auth/login", AuthController, :login
    get "/auth/callback", AuthController, :callback
  end

  scope "/", PortalWeb do
    pipe_through :browser

    live_session :authenticated,
      on_mount: [{PortalWeb.LiveUserAuth, :require_user}, PortalWeb.GatewayStatus] do
      live "/catalogue", CatalogueLive.Index
      live "/catalogue/:name", CatalogueLive.Show
      live "/requests", RequestLive.Index
    end
  end

  scope "/", PortalWeb do
    pipe_through :browser_logout

    delete "/auth/logout", AuthController, :logout
  end

  # Other scopes may use custom stacks.
  # scope "/api", PortalWeb do
  #   pipe_through :api
  # end
end
