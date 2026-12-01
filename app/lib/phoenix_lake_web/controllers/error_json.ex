defmodule PhoenixLakeWeb.ErrorJSON do
  @moduledoc """
  JSON error rendering for the /v1 API. Rendered by Phoenix for any
  unhandled exception or plug_status error (400 malformed JSON, 404 unknown
  route, 415/406 content negotiation, 500).
  """

  def render(template, _assigns) do
    %{errors: %{detail: Phoenix.Controller.status_message_from_template(template)}}
  end
end
