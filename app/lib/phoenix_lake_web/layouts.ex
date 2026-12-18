defmodule PhoenixLakeWeb.Layouts do
  @moduledoc "Root + app layouts for the M4 UI (UI_DESIGN.md design tokens)."

  use Phoenix.Component
  import Plug.CSRFProtection, only: [get_csrf_token: 0]

  embed_templates "layouts/*"

  def layout, do: %{"html" => {__MODULE__, "app"}}
end
