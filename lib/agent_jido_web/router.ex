defmodule AgentJidoWeb.Router do
  use AgentJidoWeb, :router

  use AshAuthentication.Phoenix.Router

  import AshAuthentication.Plug.Helpers

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AgentJidoWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :load_from_session
  end

  pipeline :api do
    plug :accepts, ["json"]

    plug AshAuthentication.Strategy.ApiKey.Plug,
      resource: AgentJido.Accounts.User,
      # if you want to require an api key to be supplied, set `required?` to true
      required?: false

    plug :load_from_bearer
    plug :set_actor, :user
  end

  scope "/", AgentJidoWeb do
    pipe_through :browser

    ash_authentication_live_session :authenticated_routes,
      on_mount: [{AgentJidoWeb.LiveUserAuth, :live_user_required}] do
      live "/dashboard", DashboardLive, :index
      live "/settings", SettingsLive, :index
      live "/settings/:tab", SettingsLive, :index

      live "/forge", Forge.IndexLive, :index
      live "/forge/new", Forge.NewLive, :new
      live "/forge/:session_id", Forge.ShowLive, :show

      live "/folio", FolioLive, :index

      live "/roadmap", Roadmap.IndexLive, :index
      live "/roadmap/:id", Roadmap.ShowLive, :show

      live "/demos/chat", Demos.ChatLive, :index
    end

    post "/rpc/run", AshTypescriptRpcController, :run
    post "/rpc/validate", AshTypescriptRpcController, :validate
    get "/ash-typescript", PageController, :index
  end

  scope "/api/json" do
    pipe_through [:api]

    forward "/swaggerui", OpenApiSpex.Plug.SwaggerUI,
      path: "/api/json/open_api",
      default_model_expand_depth: 4

    forward "/", AgentJidoWeb.AshJsonApiRouter
  end

  scope "/", AgentJidoWeb do
    pipe_through :browser

    ash_authentication_live_session :public_routes,
      on_mount: [{AgentJidoWeb.LiveUserAuth, :live_user_optional}] do
      live "/", HomeLive, :index
    end

    auth_routes AuthController, AgentJido.Accounts.User, path: "/auth"
    sign_out_route AuthController

    # Remove these if you'd like to use your own authentication views
    sign_in_route register_path: "/register",
                  reset_path: "/reset",
                  auth_routes_prefix: "/auth",
                  on_mount: [{AgentJidoWeb.LiveUserAuth, :live_no_user}],
                  overrides: [
                    AgentJidoWeb.AuthOverrides,
                    Elixir.AshAuthentication.Phoenix.Overrides.DaisyUI
                  ]

    # Remove this if you do not want to use the reset password feature
    reset_route auth_routes_prefix: "/auth",
                overrides: [
                  AgentJidoWeb.AuthOverrides,
                  Elixir.AshAuthentication.Phoenix.Overrides.DaisyUI
                ]

    # Remove this if you do not use the confirmation strategy
    confirm_route AgentJido.Accounts.User, :confirm_new_user,
      auth_routes_prefix: "/auth",
      overrides: [AgentJidoWeb.AuthOverrides, Elixir.AshAuthentication.Phoenix.Overrides.DaisyUI]

    # Remove this if you do not use the magic link strategy.
    magic_sign_in_route(AgentJido.Accounts.User, :magic_link,
      auth_routes_prefix: "/auth",
      overrides: [AgentJidoWeb.AuthOverrides, Elixir.AshAuthentication.Phoenix.Overrides.DaisyUI]
    )
  end

  # Other scopes may use custom stacks.
  # scope "/api", AgentJidoWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:agent_jido, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: AgentJidoWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  if Application.compile_env(:agent_jido, :dev_routes) do
    import AshAdmin.Router

    scope "/admin" do
      pipe_through :browser

      ash_admin "/"
    end
  end
end
